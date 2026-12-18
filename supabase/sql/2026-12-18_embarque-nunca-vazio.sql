-- publicar: auto
-- 18/12/2026 (Rodrigo: "reserva da Angela dia 26/12 ficou sem local de embarque, isso nao pode acontecer").
-- Causa: a Angela tem embarque so no 4h (Pier do Centro) e a lista do 7h vazia. O site mostra Pier do Centro tambem no 7h
-- (embOf usa a lista do 4h quando a do 7h esta vazia), mas o banco (_embarque_padrao) so preenchia quando a lista exata
-- do horario tinha 1 local. E lancha com 2+ locais (Miss Bardot 7h) ficava vazia "para quem fecha escolher", e ninguem escolhia.
-- Agora: reserva nova da Busios nunca nasce sem embarque quando a lancha tem algum local cadastrado.
--   1) _embarque_padrao: lista do periodo (manha/tarde) > da duracao > da outra duracao; devolve o PRIMEIRO local
--      (o mesmo que o site ja deixa marcado quando ha mais de um). Quem quiser outro troca no painel ou pela ponte.
--   2) trocar_embarque_operador aceita os locais da outra duracao quando a do horario esta vazia (igual ao site).
--   3) Preenche as reservas futuras da Busios que estao sem embarque (Angela 26/12 e Miss Bardot 20/01/2027).
-- Idempotente.

create or replace function public._embarque_padrao(p_lancha text, p_horario text)
returns text language sql stable security definer set search_path to 'public' as $function$
  select coalesce(
    case when p_horario in ('manha', 'tarde') and jsonb_typeof(e->p_horario) = 'array' then e->p_horario->>0 end,
    case when p_horario = 'dia' then
           coalesce(case when jsonb_typeof(e->'7') = 'array' then e->'7'->>0 end,
                    case when jsonb_typeof(e->'4') = 'array' then e->'4'->>0 end)
         else
           coalesce(case when jsonb_typeof(e->'4') = 'array' then e->'4'->>0 end,
                    case when jsonb_typeof(e->'7') = 'array' then e->'7'->>0 end)
    end)
  from (select l.dados->'embarque' as e from public.lanchas l where l.slug = p_lancha) x
  where p_horario in ('manha', 'tarde', 'dia')
$function$;
revoke all on function public._embarque_padrao(text, text) from public, anon, authenticated;
grant execute on function public._embarque_padrao(text, text) to service_role;

create or replace function public.trocar_embarque_operador(p_bid bigint, p_tel text, p_embarque text, p_simular boolean default true)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare
  hoje date := (now() at time zone 'America/Sao_Paulo')::date;
  d8 text := right(regexp_replace(coalesce(p_tel,''), '\D', '', 'g'), 8);
  an record; bl record; lst jsonb; chave text; escolhido text; validos jsonb := '[]'::jsonb; x text; pagos int;
  nz text := lower(btrim(regexp_replace(translate(coalesce(p_embarque,''), 'ÁÀÂÃÉÊÍÓÔÕÚÇáàâãéêíóôõúç', 'AAAAEEIOOOUCaaaaeeiooouc'), '[.\s]+$', '')));
begin
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false)) then raise exception 'Sem acesso'; end if;
  if p_bid is null then raise exception 'Informe a reserva (p_bid)'; end if;
  if length(d8) < 8 then raise exception 'Telefone do cliente obrigatorio'; end if;
  if nz = '' then raise exception 'Informe o local de embarque'; end if;
  select * into an from public.anotacoes where bloqueio_id = p_bid for update;
  select * into bl from public.bloqueios where id = p_bid;
  if an.bloqueio_id is null or bl.id is null then raise exception 'Reserva nao encontrada'; end if;
  if right(regexp_replace(coalesce(an.telefone,''), '\D', '', 'g'), 8) <> d8 then raise exception 'O telefone nao e o desta reserva'; end if;
  if an.origem is distinct from 'buzios' then raise exception 'Nao e reserva do site/Lucas'; end if;
  if bl.data < hoje then raise exception 'A data do passeio ja passou'; end if;
  select l.dados->'embarque' into lst from public.lanchas l where l.slug = bl.lancha;
  chave := case when bl.horario = 'dia' then '7'
                when bl.horario in ('manha','tarde') and jsonb_typeof(lst->bl.horario) = 'array' and jsonb_array_length(lst->bl.horario) > 0 then bl.horario
                else '4' end;
  if jsonb_typeof(lst->chave) = 'array' then validos := lst->chave; end if;
  -- 18/12/2026: lista do horario vazia usa a outra duracao (igual ao site, embOf: 7h vazio = locais do 4h e vice-versa)
  if jsonb_array_length(validos) = 0 and jsonb_typeof(lst->(case when chave = '7' then '4' else '7' end)) = 'array' then
    validos := lst->(case when chave = '7' then '4' else '7' end);
  end if;
  if jsonb_array_length(validos) = 0 then raise exception 'Lancha sem local de embarque cadastrado para esse horario: fica com a equipe'; end if;
  for x in select jsonb_array_elements_text(validos) loop
    if nz in (lower(translate(x, 'ÁÀÂÃÉÊÍÓÔÕÚÇáàâãéêíóôõúç', 'AAAAEEIOOOUCaaaaeeiooouc')),
              lower(btrim(regexp_replace(translate(x, 'ÁÀÂÃÉÊÍÓÔÕÚÇáàâãéêíóôõúç', 'AAAAEEIOOOUCaaaaeeiooouc'), '\s*\(.*\)\s*$', '')))) then escolhido := x; exit; end if;
  end loop;
  if escolhido is null then
    return jsonb_build_object('ok', false, 'motivo', 'local invalido para essa lancha e horario', 'validos', validos, 'atual', an.embarque);
  end if;
  select count(*) into pagos from public.pedidos p where p.bloqueio_id = p_bid and (p.status = 'aprovado' or p.comprovante is not null);
  if an.embarque is not distinct from escolhido and not exists (select 1 from public.pedidos p where p.bloqueio_id = p_bid and p.status <> 'cancelado' and p.embarque is distinct from escolhido) then
    return jsonb_build_object('ok', true, 'mudou', false, 'embarque', escolhido, 'bloqueio_id', p_bid, 'lancha', bl.lancha, 'data', bl.data, 'horario', bl.horario);
  end if;
  if not p_simular then
    update public.anotacoes set embarque = escolhido, atualizado_em = now() where bloqueio_id = p_bid;
    update public.pedidos set embarque = escolhido where bloqueio_id = p_bid and status <> 'cancelado' and embarque is distinct from escolhido;
  end if;
  return jsonb_build_object('ok', true, 'mudou', true, 'simulado', p_simular, 'de', an.embarque, 'embarque', escolhido, 'bloqueio_id', p_bid, 'lancha', bl.lancha,
    'data', bl.data, 'horario', bl.horario, 'pago', (coalesce(an.sinal,0) > 0 or an.comprovante is not null or pagos > 0), 'equipe_avisada', an.wa_dono_em is not null or an.wa_confirma_em is not null);
end $function$;
revoke all on function public.trocar_embarque_operador(bigint, text, text, boolean) from public, anon;
grant execute on function public.trocar_embarque_operador(bigint, text, text, boolean) to authenticated, service_role;

-- 3) reservas futuras da Busios sem embarque (fora de grupo: grupo tem local comum escolhido no lancamento)
with alvo as (
  select a.bloqueio_id, public._embarque_padrao(b.lancha, b.horario) as emb
  from public.anotacoes a join public.bloqueios b on b.id = a.bloqueio_id
  where b.data >= (now() at time zone 'America/Sao_Paulo')::date
    and coalesce(a.origem, '') <> 'fora' and a.grupo is null
    and nullif(btrim(coalesce(a.embarque, '')), '') is null
), an as (
  update public.anotacoes a set embarque = alvo.emb, atualizado_em = now()
  from alvo where a.bloqueio_id = alvo.bloqueio_id and alvo.emb is not null
  returning a.bloqueio_id, a.embarque
)
update public.pedidos p set embarque = an.embarque
from an where p.bloqueio_id = an.bloqueio_id and p.status <> 'cancelado'
  and nullif(btrim(coalesce(p.embarque, '')), '') is null;
