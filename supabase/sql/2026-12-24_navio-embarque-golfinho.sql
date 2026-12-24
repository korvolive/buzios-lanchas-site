-- publicar: auto
-- Rodrigo 2026-12-24: dia de navio de cruzeiro no Píer do Centro ou no Porto Veleiro, esse píer fica bloqueado O DIA TODO.
-- Toda venda (site, Lucas/ponte, painel Novo passeio, área do vendedor, consulta, grupo) que cairia num píer com navio
-- naquele dia já nasce no Píer do Golfinho (nunca recebe navio). Sem navio, fica o local do cadastro como sempre.
-- Não muda reserva já existente e não manda aviso a ninguém por essa troca (o aviso-navio dos administradores continua só
-- para reserva antiga ou mudada de data à mão). A mensagem de confirmação ao dono ganha "(tem navio no Píer do Centro nesse dia)"
-- via public.embarque_navio_nota(), para ele entender por que foi para o Golfinho.
--   1) navios_escala passa a ser lida pelo site (é a escala pública do porto) para mostrar o Golfinho antes de vender.
--   2) _embarque_navio(): local que vale na data (píer com navio -> Golfinho).
--   3) gatilho a1_embarque_excecao (anotacoes/consultas/pedidos): depois da exceção do dia, aplica o navio. Agora também em grupo
--      (o local comum vira Golfinho para todas as lanchas juntas) e quando a consulta/pedido grava outro local
--      (update of embarque: criar_consulta e lancar_pedido_operador regravam o local da tela).
--      Consulta/pedido que sai de um dia de navio (troca de data) volta para o local do cadastro.
--   4) trocar_embarque_operador (ponte/Lucas): não aceita píer com navio no dia; responde o Golfinho como local válido.
-- Idempotente.

-- 1) leitura pública da escala (data, horário, navio e píer: o mesmo que a escala do porto publica)
drop policy if exists navios_escala_admin on public.navios_escala;
drop policy if exists "navios_escala: todos leem" on public.navios_escala;
create policy "navios_escala: todos leem" on public.navios_escala for select using (true);
revoke all on public.navios_escala from anon, authenticated;
grant select on public.navios_escala to anon, authenticated;
grant all on public.navios_escala to service_role;

-- 2) local que vale na data
create or replace function public._golfinho() returns text language sql immutable as $f$ select 'Píer do Golfinho (Praia dos Ossos)'::text $f$;

create or replace function public._navio_no_pier(p_data date, p_pier text) returns boolean
language sql stable security definer set search_path to 'public' as $f$
  select p_data is not null and p_pier is not null and exists (select 1 from public.navios_escala n where n.data = p_data and n.pier = p_pier)
$f$;
revoke all on function public._navio_no_pier(date, text) from public, anon, authenticated;
grant execute on function public._navio_no_pier(date, text) to service_role;

create or replace function public._embarque_navio(p_lancha text, p_data date, p_embarque text) returns text
language sql stable security definer set search_path to 'public' as $f$
  select case
    when public._navio_no_pier(p_data, public._pier_navio(p_embarque))
     and coalesce((select l.dados->>'cidade' from public.lanchas l where l.slug = p_lancha), 'buzios') = 'buzios'
    then public._golfinho() else p_embarque end
$f$;
revoke all on function public._embarque_navio(text, date, text) from public, anon, authenticated;
grant execute on function public._embarque_navio(text, date, text) to service_role;

-- nome do píer com navio que mandou a reserva para o Golfinho (nulo = não foi o navio).
-- Olha a lista de locais do cadastro para esse horário (período > duração > outra duração, igual ao site/painel/_embarque_padrao).
create or replace function public._navio_pier_trocado(p_lancha text, p_data date, p_horario text, p_embarque text) returns text
language sql stable security definer set search_path to 'public' as $f$
  with l as (select l.dados->'embarque' e from public.lanchas l where l.slug = p_lancha
               and coalesce(l.dados->>'cidade', 'buzios') = 'buzios'),
  k as (
    select coalesce(
      case when p_horario in ('manha','tarde') and jsonb_typeof(e->p_horario) = 'array' and jsonb_array_length(e->p_horario) > 0 then e->p_horario end,
      case when jsonb_typeof(e->(case when p_horario = 'dia' then '7' else '4' end)) = 'array'
            and jsonb_array_length(e->(case when p_horario = 'dia' then '7' else '4' end)) > 0 then e->(case when p_horario = 'dia' then '7' else '4' end) end,
      case when jsonb_typeof(e->(case when p_horario = 'dia' then '4' else '7' end)) = 'array' then e->(case when p_horario = 'dia' then '4' else '7' end) end,
      '[]'::jsonb) lista
    from l
  )
  select case public._pier_navio(x) when 'centro' then 'Píer do Centro' when 'porto_veleiro' then 'Porto Veleiro' end
    from k, jsonb_array_elements_text(k.lista) with ordinality t(x, o)
   where p_embarque ~* 'golfinho'
     and public._navio_no_pier(p_data, public._pier_navio(x))
     -- só quando o Golfinho não era já o primeiro local (o que vem marcado)
     and coalesce(k.lista->>0, '') !~* 'golfinho'
   order by o
   limit 1
$f$;
revoke all on function public._navio_pier_trocado(text, date, text, text) from public, anon, authenticated;
grant execute on function public._navio_pier_trocado(text, date, text, text) to service_role;

-- texto curto para a mensagem ao dono/marinheiro: "tem navio no Píer do Centro nesse dia" (pt/en/es)
create or replace function public.embarque_navio_nota(p_bloqueio bigint, p_lang text default 'pt') returns text
language plpgsql stable security definer set search_path to 'public' as $f$
declare b record; emb text; pier text;
begin
  select x.lancha, x.data, x.horario into b from public.bloqueios x where x.id = p_bloqueio;
  if b.lancha is null then return null; end if;
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false) or coalesce(auth.role(), '') = 'service_role'
          or public.pode_editar(b.lancha)) then return null; end if;
  select a.embarque into emb from public.anotacoes a where a.bloqueio_id = p_bloqueio;
  pier := public._navio_pier_trocado(b.lancha, b.data, b.horario, emb);
  if pier is null then return null; end if;
  return case p_lang when 'en' then 'there is a cruise ship at ' || pier || ' that day'
                     when 'es' then 'hay crucero en ' || pier || ' ese día'
                     else 'tem navio no ' || pier || ' nesse dia' end;
end $f$;
revoke all on function public.embarque_navio_nota(bigint, text) from public, anon;
grant execute on function public.embarque_navio_nota(bigint, text) to authenticated, service_role;

-- 3) gatilho: exceção do dia (como antes) + navio
create or replace function public.tg_embarque_excecao()
returns trigger language plpgsql security definer set search_path to 'public' as $function$
declare lch text; dt date; hr text; exc text; grp boolean := false;
begin
  if tg_table_name in ('anotacoes', 'consultas') then
    grp := new.grupo is not null;
  end if;
  if tg_table_name = 'anotacoes' then
    if exists (select 1 from public.anotacoes x where x.bloqueio_id = new.bloqueio_id) then return new; end if;
    select b.lancha, b.data, b.horario into lch, dt, hr from public.bloqueios b where b.id = new.bloqueio_id;
  else
    -- pedido ligado a reserva copia o local da anotação (que já passou por aqui, e no grupo tem o local comum)
    if tg_table_name = 'pedidos' then
      if new.bloqueio_id is not null then return new; end if;
    end if;
    lch := new.lancha; dt := new.data; hr := new.horario;
    if tg_op = 'UPDATE' then
      if new.lancha is not distinct from old.lancha and new.data is not distinct from old.data then
        -- só o local mudou (tela regravou): vale só a regra do navio
        new.embarque := public._embarque_navio(lch, dt, new.embarque);
        return new;
      end if;
      -- saiu de um dia de navio: o Golfinho era por causa do navio, volta para o local do cadastro
      if not grp and new.embarque is not distinct from old.embarque
         and public._navio_pier_trocado(old.lancha, old.data, old.horario, old.embarque) is not null then
        new.embarque := coalesce(public._embarque_padrao(new.lancha, new.horario), new.embarque);
      end if;
    end if;
  end if;
  if lch is null or dt is null then return new; end if;
  if not grp then
    select e.embarque into exc from public.embarque_excecao e where e.lancha = lch and e.data = dt;
    if exc is not null then new.embarque := exc; end if;
  end if;
  new.embarque := public._embarque_navio(lch, dt, new.embarque);
  return new;
end $function$;
revoke all on function public.tg_embarque_excecao() from public, anon, authenticated;

drop trigger if exists a1_embarque_excecao on public.consultas;
create trigger a1_embarque_excecao before insert or update of lancha, data, embarque on public.consultas for each row execute function public.tg_embarque_excecao();
drop trigger if exists a1_embarque_excecao on public.pedidos;
create trigger a1_embarque_excecao before insert or update of lancha, data, embarque on public.pedidos for each row execute function public.tg_embarque_excecao();

-- 4) ponte/Lucas trocando o local: píer com navio no dia não vale; o Golfinho vale nesse dia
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
  -- 24/12/2026: dia de navio, o píer com navio sai da lista e entra o Golfinho (sem repetir)
  select coalesce(jsonb_agg(distinct_v order by ord), '[]'::jsonb) into validos
    from (select v as distinct_v, min(o) ord
            from (select public._embarque_navio(bl.lancha, bl.data, e) v, o from jsonb_array_elements_text(validos) with ordinality t(e, o)) s
           group by v) z;
  for x in select jsonb_array_elements_text(validos) loop
    if nz in (lower(translate(x, 'ÁÀÂÃÉÊÍÓÔÕÚÇáàâãéêíóôõúç', 'AAAAEEIOOOUCaaaaeeiooouc')),
              lower(btrim(regexp_replace(translate(x, 'ÁÀÂÃÉÊÍÓÔÕÚÇáàâãéêíóôõúç', 'AAAAEEIOOOUCaaaaeeiooouc'), '\s*\(.*\)\s*$', '')))) then escolhido := x; exit; end if;
  end loop;
  if escolhido is null then
    return jsonb_build_object('ok', false, 'motivo',
      case when public._navio_no_pier(bl.data, public._pier_navio(p_embarque))
           then 'tem navio nesse dia nesse pier: o embarque e no Pier do Golfinho' else 'local invalido para essa lancha e horario' end,
      'validos', validos, 'atual', an.embarque);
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

-- Conferir (sem mexer em nada)
select public._embarque_navio('miss-bardot', '2026-12-28', 'Porto Veleiro (Praia dos Ossos)') pv_28_12,
       public._embarque_navio('miss-bardot', '2026-12-29', 'Porto Veleiro (Praia dos Ossos)') pv_29_12,
       public._embarque_navio('miss-bardot', '2026-12-27', 'Píer do Centro') centro_27_12,
       public._embarque_navio('miss-bardot', '2026-12-27', 'Porto Veleiro (Praia dos Ossos)') pv_27_12;
