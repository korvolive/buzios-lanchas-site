-- publicar: auto
-- Kits de pesca vendidos pelo Lucas (Rodrigo 02/01/2027: "o Lucas consegue vender isso também, da mesma forma que o cliente fechar pelo site?").
-- Idempotente, sem dado de cliente.
-- Antes: o site gravava os kits no pedido (pedidos.pesca_kits), mas o lançamento do Lucas/operador não tinha onde pôr os kits.
-- Na Seafari (sem reserva automática) o lançamento vira CONSULTA, que espera o dono; o pedido só nasce depois (aprovação ou convite),
-- então os kits se perdiam.
-- Agora:
-- * lancar_reserva_pesca(... mesmos parâmetros do lançamento com jet ski ..., p_pesca_kits): confere os kits no servidor (lancha com kit,
--   máximo = menor entre kits da lancha e pessoas) e guarda a quantidade na consulta (consultas.pesca_kits / pesca_neto).
-- * Na aprovação (dono, administrador ou reserva automática) a anotação da pré-reserva herda os kits (anotacoes.pesca_kits) e o pedido,
--   quando nasce (na hora ou quando o cliente abre o convite), herda os kits da anotação. O valor e o líquido do dono continuam
--   calculados só pelo gatilho tg_pedido_pesca (pesca_cfg). O link do sinal já soma pesca_valor.
-- * O dono vê os kits e o líquido deles na página /aprovar/ (dono_aprovacao_ver) e no aviso (dono-aprovacao).

alter table public.consultas add column if not exists pesca_kits integer;
alter table public.consultas add column if not exists pesca_neto numeric;
alter table public.consultas drop constraint if exists consultas_pesca_kits_ck;
alter table public.consultas add constraint consultas_pesca_kits_ck
  check ((pesca_kits is null or (pesca_kits >= 0 and pesca_kits <= 100)) and (pesca_neto is null or pesca_neto >= 0));
alter table public.anotacoes add column if not exists pesca_kits integer;
alter table public.anotacoes drop constraint if exists anotacoes_pesca_kits_ck;
alter table public.anotacoes add constraint anotacoes_pesca_kits_ck check (pesca_kits is null or (pesca_kits >= 0 and pesca_kits <= 100));

-- Lançamento do Lucas/operador com kits de pesca (e jet ski, se vier)
create or replace function public.lancar_reserva_pesca(p_lancha text, p_data date, p_horario text, p_pessoas integer, p_nome text, p_tel text,
  p_email text, p_lang text, p_embarque text DEFAULT NULL::text, p_valor numeric DEFAULT NULL::numeric, p_sinal numeric DEFAULT NULL::numeric,
  p_hora_ini text DEFAULT NULL::text, p_hora_fim text DEFAULT NULL::text, p_obs text DEFAULT NULL::text, p_jetski uuid DEFAULT NULL::uuid,
  p_jetski_min integer DEFAULT NULL::integer, p_jetski_ini text DEFAULT NULL::text, p_jetski_cortesia boolean DEFAULT false,
  p_jetski_sozinho boolean DEFAULT false, p_pesca_kits integer DEFAULT 0)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare k int := greatest(coalesce(p_pesca_kits, 0), 0); c record; nt numeric; vl numeric; r jsonb; cid bigint; mx int; ob text;
begin
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false)) then raise exception 'Sem acesso'; end if;
  if k > 0 then
    c := public.pesca_cfg(p_lancha);
    if c.kits is null then raise exception 'PESCA_INDISPONIVEL: a lancha % não tem kit de pesca', p_lancha; end if;
    mx := least(c.kits, coalesce(p_pessoas, c.kits));
    if k > mx then raise exception 'PESCA_KITS: máximo % kit(s) de pesca nesta reserva (a lancha tem %, o grupo tem % pessoas)', mx, c.kits, p_pessoas; end if;
    nt := k * c.neto; vl := k * c.valor;
  end if;
  -- reserva automática: a aprovação acontece dentro do lançamento; a anotação lê a quantidade daqui
  perform set_config('app.pesca_lanc', case when k > 0 then k::text else '' end, true);
  begin
    if p_jetski is not null then
      r := public.lancar_reserva_com_jetski(p_lancha, p_data, p_horario, p_pessoas, p_nome, p_tel, p_email, p_lang, p_embarque, p_valor, p_sinal,
             p_hora_ini, p_hora_fim, p_obs, p_jetski, p_jetski_min, p_jetski_ini, p_jetski_cortesia, p_jetski_sozinho);
    else
      r := public.lancar_reserva_operador(p_lancha, p_data, p_horario, p_pessoas, p_nome, p_tel, p_email, p_lang, p_embarque, p_valor, p_sinal,
             p_hora_ini, p_hora_fim, p_obs);
    end if;
  exception when others then
    perform set_config('app.pesca_lanc', '', true);
    raise;
  end;
  perform set_config('app.pesca_lanc', '', true);
  cid := (r->>'cid')::bigint;
  -- consulta esperando o dono (ou relançada): guarda os kits; zero limpa o que havia
  if cid is not null then
    ob := case when k > 0 then k || ' kit' || case when k > 1 then 's' else '' end || ' de pesca' end;
    update public.consultas set pesca_kits = nullif(k, 0), pesca_neto = nt,
           obs = nullif(left(concat_ws(' · ', nullif(regexp_replace(coalesce(obs, ''), '( · )?\d+ kits? de pesca', '', 'g'), ''), ob), 300), '')
     where id = cid;
  end if;
  return r || jsonb_build_object('pesca', case when k > 0 then jsonb_build_object('kits', k, 'valor', vl) end);
end $$;
revoke all on function public.lancar_reserva_pesca(text, date, text, integer, text, text, text, text, text, numeric, numeric, text, text, text, uuid, integer, text, boolean, boolean, integer) from public, anon;
grant execute on function public.lancar_reserva_pesca(text, date, text, integer, text, text, text, text, text, numeric, numeric, text, text, text, uuid, integer, text, boolean, boolean, integer) to authenticated, service_role;

-- Aprovação: a anotação da pré-reserva herda os kits (do lançamento na hora ou da consulta do mesmo cliente/lancha/dia/horário)
-- sem security definer: current_user mostra quem está inserindo (as funções do sistema, nunca o navegador)
create or replace function public.tg_anotacao_pesca()
returns trigger language plpgsql set search_path to 'public' as $$
declare b public.bloqueios; k int; t text := regexp_replace(coalesce(new.telefone, ''), '\D', '', 'g');
begin
  if new.pesca_kits is not null or new.origem is distinct from 'buzios' or current_user in ('authenticated', 'anon') then return new; end if;
  k := nullif(current_setting('app.pesca_lanc', true), '')::int;
  if k is null and length(t) >= 8 then
    select * into b from public.bloqueios where id = new.bloqueio_id;
    if b.id is not null then
      select x.pesca_kits into k from public.consultas x
       where x.pesca_kits > 0 and x.lancha = b.lancha and x.data = b.data and x.horario = b.horario
         and regexp_replace(coalesce(x.telefone, ''), '\D', '', 'g') = t
       order by x.id desc limit 1;
    end if;
  end if;
  if k > 0 then new.pesca_kits := k; end if;
  return new;
end $$;
revoke all on function public.tg_anotacao_pesca() from public, anon, authenticated;
drop trigger if exists a_anotacao_pesca on public.anotacoes;
create trigger a_anotacao_pesca before insert on public.anotacoes for each row execute function public.tg_anotacao_pesca();

-- Pedido criado a partir da pré-reserva (só pelas funções do sistema): herda os kits. Nunca derruba o pedido:
-- kits acima do que cabe hoje (grupo menor, dono mudou) são reduzidos; lancha sem kit fica sem.
create or replace function public.tg_pedido_pesca_lancado()
returns trigger language plpgsql set search_path to 'public' as $$
declare k int; c record;
begin
  if new.bloqueio_id is null or coalesce(new.pesca_kits, 0) > 0 or current_user in ('authenticated', 'anon') then return new; end if;
  select n.pesca_kits into k from public.anotacoes n where n.bloqueio_id = new.bloqueio_id;
  if not (k > 0) then return new; end if;
  c := public.pesca_cfg(new.lancha);
  if c.kits is null then return new; end if;
  new.pesca_kits := least(k, c.kits, coalesce(new.pessoas, k));
  return new;
end $$;
revoke all on function public.tg_pedido_pesca_lancado() from public, anon, authenticated;
drop trigger if exists a_pedido_pesca_lancado on public.pedidos;
-- nome começa com "a_" para rodar antes do gatilho pedido_pesca, que calcula valor e líquido
create trigger a_pedido_pesca_lancado before insert on public.pedidos for each row execute function public.tg_pedido_pesca_lancado();

-- Página do dono (/aprovar/): o líquido dos kits entra no que ele recebe (pago inteiro online, junto com o sinal)
CREATE OR REPLACE FUNCTION public.dono_aprovacao_ver(tok uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a public.aprovacoes_dono%rowtype; c public.consultas%rowtype; p public.pedidos%rowtype; hoje date := (now() at time zone 'America/Sao_Paulo')::date;
        est text; nm text; neto numeric; tot numeric; sin numeric; emb numeric; ant numeric; cli text;
        bq record; extra jsonb := '{}'::jsonb; pg boolean; bc timestamptz;
begin
  select * into a from public.aprovacoes_dono where token = tok;
  if a.id is null then return jsonb_build_object('estado', 'invalido'); end if;
  select nome into nm from public.lanchas where slug = a.lancha;
  -- pedido feito pelo cliente no site (sem consulta)
  if a.consulta_id is null and a.pedido_id is not null then
    select * into p from public.pedidos where id = a.pedido_id;
    if p.id is null then est := 'resolvida';
    elsif p.status = 'cancelado' and a.resposta = 'aprovou' and p.motivo = 'sinal' then est := 'resolvida'; -- aprovado, mas o cliente não pagou no prazo
    elsif p.status in ('recusado', 'cancelado') then est := 'recusada';
    elsif p.status = 'aprovado' or p.sinal_liberado_em is not null or p.bloqueio_id is not null then est := 'aprovada';
    elsif p.data < hoje then est := 'vencida';
    else est := 'pendente';
    end if;
    if p.id is not null then
      select nome into cli from public.clientes where user_id = p.cliente;
      begin neto := coalesce(public._neto_hora_extra(p.lancha, p.data, p.horario, p.hora_ini, p.hora_fim, null), public.preco_neto_tabela(p.lancha, p.data, p.horario)); exception when others then neto := null; end;  -- 18/12: dono vê o líquido com a hora extra
      tot := nullif(coalesce(p.preco_cliente, p.preco_base), 0);
      if tot is null then begin tot := public._valor_na_data(p.lancha, p.data, p.horario, false); exception when others then tot := null; end; end if;
      tot := tot - coalesce(p.cupom_valor, 0);
      neto := neto - least(greatest(coalesce(p.cupom_dono, 0), 0), greatest(coalesce(p.cupom_valor, 0), 0));
      if neto > 0 then neto := neto + coalesce(p.pesca_neto, 0); end if;  -- 02/01/2027: kits de pesca (pagos online ao dono)
      if tot > 0 and neto > 0 then
        sin := coalesce(nullif(p.sinal_valor, 0), round(tot / 2));
        emb := greatest(tot - sin, 0);
        ant := neto - emb;
      end if;
      pg := p.status = 'aprovado' or p.comprovante_em is not null
            or exists (select 1 from public.anotacoes n where n.bloqueio_id = p.bloqueio_id and (coalesce(n.sinal, 0) > 0 or n.comprovante_em is not null));
      select b.criado_em into bc from public.bloqueios b where b.id = p.bloqueio_id;
      if est = 'resolvida' and p.data >= hoje then
        extra := jsonb_build_object('liberada', true);
      elsif bc is not null then
        extra := jsonb_build_object('pago', pg) || case when pg then '{}'::jsonb else jsonb_build_object('pago_ate', public._prazo_pre_fim(bc, p.data)) end;
      elsif est = 'pendente' then
        extra := jsonb_build_object('pago', pg, 'segura_h', round(extract(epoch from public._prazo_pre(p.data)) / 3600.0, 1),
                                    'segura_ate', public._prazo_pre_fim(now(), p.data));
      else
        extra := jsonb_build_object('sem_prazo', true, 'pago', pg); -- aprovado antes de 11/12/2026 (sem pré-reserva)
      end if;
    end if;
    return jsonb_build_object('estado', est, 'resposta', a.resposta, 'lancha', coalesce(nm, a.lancha), 'data', a.data, 'horario', a.horario,
      'hora_ini', p.hora_ini, 'hora_fim', p.hora_fim, 'pessoas', p.pessoas, 'cliente', nullif(split_part(coalesce(cli, ''), ' ', 1), ''),
      'neto', neto, 'antecipado', ant, 'embarque', emb, 'pedido', a.pedido_id, 'pesca_kits', nullif(p.pesca_kits, 0)) || extra;
  end if;
  select * into c from public.consultas where id = a.consulta_id;
  if c.id is null then
    -- a consulta vira pré-reserva ao ser aprovada: acha a pré-reserva (mesma lancha, data, horário e telefone do cliente)
    select b.id, b.criado_em, b.data, n.hora_ini, n.hora_fim, n.pessoas, n.cliente,
           (coalesce(n.sinal, 0) > 0 or n.comprovante_em is not null) as pago
      into bq
      from public.bloqueios b join public.anotacoes n on n.bloqueio_id = b.id
     where b.lancha = a.lancha and b.data = a.data and public.choca_horario(b.horario, a.horario)
       and right(regexp_replace(coalesce(n.telefone, ''), '\D', '', 'g'), 8) = a.tel_fim
     order by b.criado_em desc limit 1;
    if bq.id is not null then
      est := 'aprovada';
      extra := jsonb_build_object('pago', bq.pago, 'hora_ini', bq.hora_ini, 'hora_fim', bq.hora_fim, 'pessoas', bq.pessoas,
                                  'cliente', nullif(split_part(coalesce(bq.cliente, ''), ' ', 1), ''))
            || case when bq.pago then '{}'::jsonb else jsonb_build_object('pago_ate', public._prazo_pre_fim(bq.criado_em, bq.data)) end;
    else
      est := 'resolvida';
      -- o dono aprovou e a pré-reserva sumiu antes do passeio: o cliente não pagou (ou desistiu) e a lancha está livre de novo
      if a.resposta = 'aprovou' and a.data >= hoje then extra := jsonb_build_object('liberada', true); end if;
    end if;
  elsif c.recusada_em is not null then est := 'recusada';
  elsif c.data < hoje then est := 'vencida';
  else est := 'pendente';
  end if;
  if c.id is not null then
    neto := c.neto_garantido;
    if neto is null then begin neto := coalesce(public._neto_hora_extra(c.lancha, c.data, c.horario, c.hora_ini, c.hora_fim, null), public.preco_neto_tabela(c.lancha, c.data, c.horario)); exception when others then neto := null; end; end if;  -- 18/12: com hora extra
    if neto > 0 then neto := neto + coalesce(c.pesca_neto, 0); end if;  -- 02/01/2027: kits de pesca lançados pelo Lucas
    tot := c.valor;
    if tot is null then begin tot := public.preco_tabela(c.lancha, c.data, c.horario); exception when others then tot := null; end; end if;
    if tot > 0 and neto > 0 then
      sin := coalesce(nullif(c.sinal, 0), round(tot / 2));
      emb := greatest(tot - sin, 0);
      ant := neto - emb;
    end if;
  end if;
  return jsonb_build_object('estado', est, 'resposta', a.resposta, 'lancha', coalesce(nm, a.lancha), 'data', a.data, 'horario', a.horario,
    'hora_ini', c.hora_ini, 'hora_fim', c.hora_fim, 'pessoas', c.pessoas, 'cliente', nullif(split_part(coalesce(c.nome, ''), ' ', 1), ''),
    'neto', neto, 'antecipado', ant, 'embarque', emb, 'pesca_kits', nullif(c.pesca_kits, 0))
    || jsonb_strip_nulls(extra)
    || case when est = 'pendente' then jsonb_build_object(
         'segura_h', round(extract(epoch from public._prazo_pre(c.data)) / 3600.0, 1),
         'segura_ate', public._prazo_pre_fim(now(), c.data)) else '{}'::jsonb end;
end $function$;
