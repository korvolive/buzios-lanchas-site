-- publicar: auto
-- 29/12/2026 (Rodrigo): reserva de grupo (2+ lanchas) embarca toda junta no mesmo local, e a prioridade é sempre o Píer do Golfinho.
-- Os donos não podem trocar o embarque da lancha deles quando ela está num grupo.
-- Antes:
--   * lancar_grupo_operador só usava o Golfinho se TODAS as lanchas tivessem o Golfinho no cadastro; senão pegava outro local comum
--     ou recusava o grupo ("não têm um local de embarque em comum"), ex.: Seafari (só Cais dos Pescadores) + Les Zuzu 4h (só Golfinho).
--   * adicionar_lancha_pre_reserva (grupo montado pelo Lucas: /lancar + /adicionar) copiava o local da principal, que podia não ser o Golfinho.
--   * o dono conseguia trocar pelo painel o embarque só da lancha dele, separando o grupo; a ponte (trocar_embarque_operador) também trocava uma só.
-- Agora:
--   1) lancar_grupo_operador: grupo sempre no Golfinho (outro local só se o operador pedir um que todas as lanchas aceitam).
--   2) adicionar_lancha_pre_reserva: ao formar ou crescer o grupo, todas as lanchas ficam no Golfinho.
--   3) gatilho a3_grupo_embarque_travado: em reserva de grupo só o administrador (ou o servidor) troca o embarque. Dono e operador
--      (inclusive a ponte via trocar_embarque_operador) recebem a recusa com o motivo.
-- Fora de grupo nada muda. create or replace com as mesmas assinaturas: as permissões continuam. Idempotente.

-- 3) trava: dono não troca o embarque de lancha em grupo
create or replace function public.tg_grupo_embarque_travado()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if old.grupo is null or new.embarque is not distinct from old.embarque then return new; end if;
  if public.e_admin() or auth.role() = 'service_role' or current_setting('app.auto_op', true) = '1' then return new; end if;
  raise exception 'Reserva de grupo: todas as lanchas embarcam juntas no mesmo local. Só a Búzios Lanchas troca o local de embarque do grupo.'
    using errcode = 'P0001';
end $$;
revoke all on function public.tg_grupo_embarque_travado() from public, anon, authenticated;

drop trigger if exists a3_grupo_embarque_travado on public.anotacoes;
create trigger a3_grupo_embarque_travado before update of embarque on public.anotacoes
  for each row execute function public.tg_grupo_embarque_travado();

-- 1) lançamento do grupo pelo painel/ponte: Golfinho sempre
create or replace function public.lancar_grupo_operador(p_itens jsonb, p_data date, p_horario text, p_nome text, p_tel text, p_email text, p_lang text, p_embarque text DEFAULT NULL::text, p_sinal numeric DEFAULT NULL::numeric, p_hora_ini text DEFAULT NULL::text, p_hora_fim text DEFAULT NULL::text, p_obs text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare g uuid := gen_random_uuid(); n int; it jsonb; i int := 0; ids bigint[] := '{}'; vs numeric[] := '{}'; tot numeric := 0; usado numeric := 0;
        s numeric; cid bigint; pes int := 0; v numeric; mins numeric := 0; sobra numeric;
        golfinho constant text := 'Píer do Golfinho (Praia dos Ossos)'; comum text[] := null; locs text[]; emb text;
begin
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false)) then raise exception 'Sem acesso'; end if;
  n := coalesce(jsonb_array_length(p_itens), 0);
  if n < 2 or n > 5 then raise exception 'O grupo precisa de 2 a 5 lanchas'; end if;
  if (select count(distinct x->>'lancha') from jsonb_array_elements(p_itens) x) <> n then raise exception 'Cada lancha só uma vez no grupo'; end if;
  -- locais em comum no período (manha/tarde/dia, senão 4h ou 7h); o Golfinho vale para todas em grupo (Rodrigo 29/12/2026)
  for it in select * from jsonb_array_elements(p_itens) loop
    select array(select jsonb_array_elements_text(coalesce(l.dados->'embarque'->p_horario, l.dados->'embarque'->(case when p_horario = 'dia' then '7' else '4' end))))
      into locs from public.lanchas l where l.slug = it->>'lancha';
    if coalesce(cardinality(locs), 0) > 0 then
      comum := case when comum is null then locs else array(select unnest(comum) intersect select unnest(locs)) end;
    end if;
  end loop;
  emb := nullif(trim(coalesce(p_embarque, '')), '');
  -- outro local só quando o operador pediu um que todas as lanchas aceitam; senão Golfinho
  if emb is null or emb = golfinho or comum is null or not (emb = any(comum)) then emb := golfinho; end if;
  for it in select * from jsonb_array_elements(p_itens) loop
    v := coalesce(nullif(it->>'valor','')::numeric, public.preco_tabela(it->>'lancha', p_data, p_horario), 0);
    vs := vs || v; tot := tot + v; mins := mins + ceil(v * 0.1); pes := pes + coalesce((it->>'pessoas')::int, 0);
  end loop;
  if p_sinal is not null and p_sinal > 0 and tot > 0 and p_sinal < mins then
    raise exception 'Sinal do grupo: zero (pré-reserva) ou no mínimo R$ % (10%% de cada lancha)', to_char(mins, 'FM999G999');
  end if;
  sobra := coalesce(p_sinal, 0) - mins;
  for it in select * from jsonb_array_elements(p_itens) loop
    i := i + 1;
    s := case when p_sinal is null then null when p_sinal = 0 then 0
              when i = n then p_sinal - usado
              else ceil(vs[i] * 0.1) + floor(sobra * vs[i] / nullif(tot, 0)) end;
    usado := usado + coalesce(s, 0);
    cid := public.lancar_pedido_operador(it->>'lancha', p_data, p_horario, (it->>'pessoas')::int, p_nome, p_tel, p_email, p_lang, emb,
                                         nullif(it->>'valor','')::numeric, s, p_hora_ini, p_hora_fim, p_obs);
    ids := ids || cid;
  end loop;
  update public.consultas set grupo = g, embarque = emb,
         obs = concat_ws(' · ', '👥 Grupo de ' || pes || ' pessoas em ' || n || ' lanchas', nullif(obs, ''))
   where id = any(ids);
  return jsonb_build_object('grupo', g, 'ids', to_jsonb(ids), 'embarque', emb);
end $function$;

-- 2) grupo montado pelo Lucas (/lancar + /adicionar): todas no Golfinho
create or replace function public.adicionar_lancha_pre_reserva(p_bid bigint, p_lancha text, p_pessoas integer, p_valor numeric DEFAULT NULL::numeric, p_obs text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare b public.bloqueios%rowtype; a public.anotacoes%rowtype; g uuid; cid bigint; r jsonb; nb bigint; em text; lg text; n int;
        pr record; np bigint; nm text; hoje date := (now() at time zone 'America/Sao_Paulo')::date;
        golfinho constant text := 'Píer do Golfinho (Praia dos Ossos)';
begin
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false)) then raise exception 'Sem acesso'; end if;
  select * into b from public.bloqueios where id = p_bid for update;
  select * into a from public.anotacoes where bloqueio_id = p_bid for update;
  if b.id is null or a.bloqueio_id is null then raise exception 'Pré-reserva não encontrada'; end if;
  if a.origem is distinct from 'buzios' or not (a.valor > 0) or coalesce(a.sinal, 0) <> 0 or a.comprovante is not null then
    raise exception 'Só dá para adicionar lancha a uma pré-reserva sem sinal'; end if;
  if b.data < hoje then raise exception 'A data já passou'; end if;
  g := a.grupo;
  -- grupo começa pela reserva principal: o prazo é o dela
  if g is not null then select * into b from public.bloqueios where id = (select min(x.bloqueio_id) from public.anotacoes x where x.grupo = g); end if;
  if now() >= public._prazo_pre_fim(b.criado_em, b.data) then raise exception 'O prazo desta pré-reserva já acabou'; end if;
  if exists (select 1 from public.anotacoes x join public.pedidos p on p.bloqueio_id = x.bloqueio_id
              where (x.bloqueio_id = p_bid or (g is not null and x.grupo = g))
                and (p.status = 'aprovado' or p.comprovante_em is not null or coalesce(x.sinal, 0) <> 0 or x.comprovante is not null
                     or exists (select 1 from public.pagamentos_asaas q where q.pedido = p.id and q.pago_em is not null)
                     or exists (select 1 from public.pagamentos_pp q where q.pedido = p.id and (q.pago_em is not null or q.captura is not null)))) then
    raise exception 'Esta reserva já tem pagamento: lance a nova lancha separada'; end if;
  if exists (select 1 from public.pagamentos_asaas q join public.pedidos p on p.id = q.pedido join public.anotacoes x on x.bloqueio_id = p.bloqueio_id
              where (x.bloqueio_id = p_bid or (g is not null and x.grupo = g)) and q.metodo = 'cartao' and q.pago_em is null
                and q.status in ('CONFIRMED', 'RECEIVED')) then
    raise exception 'Pagamento em andamento: espere confirmar'; end if;
  if g is null then g := gen_random_uuid(); update public.anotacoes set grupo = g where bloqueio_id = p_bid; end if;
  select count(*) into n from public.anotacoes where grupo = g;
  if n >= 5 then raise exception 'O grupo já tem 5 lanchas'; end if;
  if exists (select 1 from public.anotacoes x join public.bloqueios y on y.id = x.bloqueio_id where x.grupo = g and y.lancha = p_lancha) then
    raise exception 'Essa lancha já está nesta reserva'; end if;
  select nullif(btrim(email), '') into em from public.convites where bloqueio_id = p_bid;
  if em is null and a.cliente_conta is not null then
    select u.email into em from auth.users u where u.id = a.cliente_conta and u.email !~* '@sem-email';
  end if;
  select coalesce(nullif(u.raw_user_meta_data->>'lang', ''), 'pt') into lg from auth.users u where u.id = a.cliente_conta;
  nm := coalesce(nullif(btrim(a.cliente), ''), (select nullif(btrim(c.nome), '') from public.clientes c where c.user_id = a.cliente_conta));
  if nm is null or position(' ' in nm) = 0 then nm := concat_ws(' ', nullif(nm, ''), 'Cliente'); end if;
  cid := public.lancar_pedido_operador(p_lancha, b.data, b.horario, p_pessoas, nm, a.telefone, em, coalesce(lg, 'pt'), golfinho,
                                       p_valor, 0, a.hora_ini, a.hora_fim, p_obs);
  update public.consultas set grupo = g, manter_anterior = true, embarque = golfinho,
         obs = concat_ws(' · ', '👥 Junto com a ' || coalesce((select l.nome from public.lanchas l where l.slug = b.lancha), b.lancha), nullif(obs, ''))
   where id = cid;
  perform set_config('app.auto_op', '1', true);
  r := public._aprovar_consulta(cid, false);
  nb := (r->>'bid')::bigint;
  -- grupo embarca junto no Golfinho (Rodrigo 29/12/2026); o pedido acompanha pelo gatilho z_embarque_pedido_segue
  update public.anotacoes set embarque = golfinho where grupo = g and embarque is distinct from golfinho;
  update public.consultas set embarque = golfinho where grupo = g and embarque is distinct from golfinho;
  perform set_config('app.auto_op', '', true);
  -- mesmo prazo do grupo, e o convite da principal já leva o cliente às duas (o robô não manda outro convite)
  update public.bloqueios set criado_em = b.criado_em where id = nb;
  update public.anotacoes set wa_convite_em = coalesce(wa_convite_em, now()), aviso_wa_em = coalesce(aviso_wa_em, now()) where bloqueio_id = nb;
  select p.id, p.paypal_link, p.pagar_ate into pr from public.pedidos p where p.status = 'pendente'
     and p.bloqueio_id = (select min(x.bloqueio_id) from public.anotacoes x where x.grupo = g);
  select id into np from public.pedidos where bloqueio_id = nb;
  -- as outras lanchas usam o link da principal: o robô não manda link separado
  update public.pedidos p set pagar_ate = coalesce(pr.pagar_ate, p.pagar_ate), paypal_link = coalesce(pr.paypal_link, p.paypal_link),
         wa_central_em = coalesce(p.wa_central_em, now()), atualizado_em = now()
   where p.status = 'pendente' and p.id is distinct from pr.id and p.bloqueio_id in (select x.bloqueio_id from public.anotacoes x where x.grupo = g);
  perform public._prazo_curto_grupo(nb); -- grupo vence rápido (Rodrigo 2026-12-10)
  return jsonb_build_object('ok', true, 'grupo', g, 'bloqueio', nb, 'pedido', np, 'principal', pr.id, 'link', pr.paypal_link,
                            'convite', r->>'convite', 'data', b.data, 'horario', b.horario, 'hora_ini', a.hora_ini, 'hora_fim', a.hora_fim,
                            'embarque', golfinho);
end $function$;
