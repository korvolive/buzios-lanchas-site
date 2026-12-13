-- publicar: auto
-- 13/12/2026 (caso Hugo, pedido 282): o cliente escolhe o embarque DEPOIS do lancamento (e ate depois do sinal pago). Antes nao havia ferramenta.
-- Grava anotacoes.embarque e pedidos.embarque (nao cancelados). So local valido da lancha para a duracao (dados.embarque: manha/tarde se houver, senao 4; dia = 7).
-- Aceita o nome exato ou so a parte antes do parentese, sem acento/maiuscula. Igual ao atual = nada muda (idempotente). Nunca mexe em valor/sinal/data/lancha/horario.
-- Devolve se a equipe ja tinha sido avisada (wa_dono_em) para a ponte disparar o reaviso.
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
-- Acesso: a ponte da VPS chama com a sessao do OPERADOR (papel authenticated), igual a atualizar_cliente_operador e lancar_reserva_operador;
-- a funcao confere e_admin() ou papel_painel()='operador' por dentro. So service_role quebraria a ponte.
revoke all on function public.trocar_embarque_operador(bigint, text, text, boolean) from public, anon;
grant execute on function public.trocar_embarque_operador(bigint, text, text, boolean) to authenticated, service_role;
