-- publicar: auto
-- Rodrigo 2026-12-06: parceiros e vendedores viram um grupo só, "vendedores". Links, QR e códigos não mudam.
-- A coluna vendedores.parceiro continua existindo, mas agora quer dizer só "dá desconto pelo QR Code" (botão on/off
-- do administrador no perfil do vendedor; os parceiros de antes já estão com ele ligado). O desconto do 1º passeio
-- (desc_pct), a conta da comissão por cima da tabela e o selo "Desconto especial" seguem essa coluna, como antes.
-- O que deixa de ser diferença:
--   * ferramentas de venda ("Fazer uma venda", comissão combinada, lista de clientes, convidar sócio) valem para todos;
--   * nos avisos (sinal pago, nova reserva etc.) quem trouxe aparece sempre como "vendedor <empresa ou nome>";
--   * no painel (cliente do vendedor) a empresa aparece para todos.
-- O WhatsApp do site vai sempre para o número da Búzios Lanchas com o código (ref.), mudança no index.html.
-- Idempotente: só create or replace.

-- botão do administrador: liga/desliga o desconto pelo QR Code sem mexer na comissão nem no código
create or replace function public.definir_desconto_qr(uid uuid, sim boolean)
returns boolean language plpgsql security definer set search_path to 'public' as $f$
begin
  if not e_admin() then raise exception 'Só o administrador'; end if;
  if not exists (select 1 from vendedores where user_id = uid) then raise exception 'Não é vendedor'; end if;
  update vendedores set parceiro = coalesce(sim, false),
         desc_pct = case when coalesce(sim, false) and not (coalesce(desc_pct, 0) > 0) then 5 else desc_pct end
   where user_id = uid;
  return coalesce(sim, false);
end $f$;
revoke all on function public.definir_desconto_qr(uuid, boolean) from public, anon;
grant execute on function public.definir_desconto_qr(uuid, boolean) to authenticated;

-- convidar sócio: agora também para quem dá desconto pelo QR
create or replace function public.criar_convite_socio(c uuid)
returns void language plpgsql security definer set search_path to 'public' as $function$
declare v vendedores%rowtype; pct numeric := 50; -- meio a meio
begin
  select * into v from vendedores where user_id = auth.uid() and ativo;
  if v.user_id is null then raise exception 'vendedor' using errcode = 'P0001'; end if;
  if v.indicado_por is not null then raise exception 'um_nivel' using errcode = 'P0001'; end if;
  if (select count(*) from convites_socio where de = v.user_id and criado_em > now() - interval '1 day') >= 30 then
    raise exception 'limite' using errcode = 'P0001';
  end if;
  insert into convites_socio (codigo, de, pct) values (c, v.user_id, pct);
end $function$;

create or replace function public.aceitar_convite_socio(c uuid)
returns text language plpgsql security definer set search_path to 'public' as $function$
declare x convites_socio%rowtype; uid uuid := auth.uid();
begin
  if uid is null then raise exception 'login'; end if;
  select * into x from convites_socio where codigo = c for update;
  if x.codigo is null then return 'invalido'; end if;
  if x.usado_por = uid then return 'ok'; end if;
  if x.usado_por is not null or x.criado_em < now() - interval '30 days' then return 'invalido'; end if;
  if x.de = uid then return 'proprio'; end if;
  if public.e_admin() then return 'admin'; end if;
  if exists (select 1 from vendedores where user_id = uid) then return 'ja_vendedor'; end if;
  if not exists (select 1 from vendedores where user_id = x.de and ativo and indicado_por is null) then return 'invalido'; end if;
  if exists (select 1 from cliente_vendedor where cliente = uid and ate > now() and vendedor <> x.de) then return 'cliente_de_outro'; end if;
  perform public.criar_vendedor_auto(uid);
  update vendedores set indicado_por = x.de, indicacao_pct = x.pct where user_id = uid;
  update convites_socio set usado_por = uid, usado_em = now() where codigo = c;
  return 'ok';
end $function$;

-- "Fazer uma venda": vale para todos os vendedores
create or replace function public.lancar_pedido_vendedor(p_lancha text, p_data date, p_horario text, p_pessoas integer, p_nome text, p_tel text, p_email text, p_lang text, p_embarque text DEFAULT NULL::text, p_valor numeric DEFAULT NULL::numeric, p_comissao numeric DEFAULT NULL::numeric, p_hora_ini text DEFAULT NULL::text, p_hora_fim text DEFAULT NULL::text, p_obs text DEFAULT NULL::text)
returns bigint language plpgsql security definer set search_path to 'public' as $function$
declare nid bigint; vd public.vendedores%rowtype; dig text := regexp_replace(coalesce(p_tel,''), '\D', '', 'g'); v numeric; com numeric; tet numeric;
        hoje date := (now() at time zone 'America/Sao_Paulo')::date; em text := lower(trim(coalesce(p_email,''))); jc int4range;
begin
  select * into vd from public.vendedores where user_id = auth.uid() and ativo;
  if vd.user_id is null then raise exception 'Só vendedor pode lançar pedido'; end if;
  if length(trim(coalesce(p_nome,''))) < 5 or position(' ' in trim(p_nome)) = 0 or length(p_nome) > 120 then raise exception 'Escreva nome e sobrenome do cliente'; end if;
  if length(dig) < 10 or length(dig) > 16 then raise exception 'WhatsApp do cliente inválido'; end if;
  -- e-mail opcional (2026-11-04): o vendedor manda o link pelo WhatsApp dele
  if em <> '' and (em !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' or length(em) > 200) then raise exception 'E-mail do cliente inválido'; end if;
  if p_data < hoje or p_data > hoje + 730 then raise exception 'Data inválida'; end if;
  if not exists (select 1 from public.lanchas where slug = p_lancha) then raise exception 'Lancha não existe'; end if;
  if not public._horario_ok(coalesce(p_horario,''), p_data) then raise exception 'Horário inválido'; end if;
  if p_pessoas is null or p_pessoas < 1 or p_pessoas > public._capacidade(p_lancha) then raise exception 'Pessoas acima da capacidade da lancha (%)', public._capacidade(p_lancha); end if;
  if length(coalesce(p_embarque,'')) > 120 or length(coalesce(p_obs,'')) > 300 then raise exception 'Texto longo demais'; end if;
  if (p_hora_ini is null) <> (p_hora_fim is null) or (p_hora_ini is not null and not (public._hora_ok(p_hora_ini) and public._hora_ok(p_hora_fim) and p_hora_fim > p_hora_ini)) then
    raise exception 'Confira a hora de entrada e de saída'; end if;
  if exists (select 1 from public.bloqueios x where x.lancha = p_lancha and x.data = p_data and x.revenda is null and public.choca_horario(x.horario, p_horario)) then
    raise exception 'Esse horário já está ocupado nessa lancha'; end if;
  -- vendedor só vende no horário padrão (Rodrigo 2026-11-04): 4h = 10h-14h ou 14h-18h, 7h = 10h-17h
  p_hora_ini := case p_horario when 'manha' then '10:00' when 'tarde' then '14:00' when 'dia' then '10:00' else null end;
  p_hora_fim := case p_horario when 'manha' then '14:00' when 'tarde' then '18:00' when 'dia' then '17:00' else null end;
  -- exceção (Rodrigo 2026-12-04): tarde vendida começando entre 13h e 14h libera a manhã adiantada (ex.: 9h-13h)
  if p_horario = 'manha' then jc := public._manha_cedo(p_lancha, p_data, null); end if;
  if jc is not null then
    p_hora_ini := to_char(make_time(lower(jc) / 60, lower(jc) % 60, 0), 'HH24:MI');
    p_hora_fim := to_char(make_time(upper(jc) / 60, upper(jc) % 60, 0), 'HH24:MI');
  end if;
  v := public.preco_tabela(p_lancha, p_data, p_horario);
  if v is null or v <= 0 then raise exception 'Essa lancha não tem preço de tabela nesse dia. Fale com a Búzios Lanchas'; end if;
  com := round(coalesce(p_comissao, 0)); tet := public._teto_comissao_manual(v);
  if com < 0 or com > tet then raise exception 'A comissão vai de R$ 0 até R$ % (no máximo R$ 1.500 e 30%% do valor)', tet; end if;
  if (select count(*) from public.consultas where criado_por = auth.uid() and criado_em > now() - interval '1 day') >= 20 then raise exception 'Limite de pedidos do dia'; end if;
  insert into public.consultas (chamou, wa_resposta_em, criado_por, vendedor, comissao_vend, lancha, data, horario, pessoas, embarque, nome, telefone, email, lang,
                                valor, hora_ini, hora_fim, obs)
    values (true, now(), auth.uid(), auth.uid(), com, p_lancha, p_data, p_horario, p_pessoas, nullif(trim(coalesce(p_embarque,'')),''), trim(p_nome), trim(p_tel),
            em, case when p_lang in ('pt','en','es') then p_lang else 'pt' end,
            v + com, p_hora_ini, p_hora_fim, nullif(trim(coalesce(p_obs,'')),''))
    returning id into nid;
  return nid;
end $function$;

create or replace function public.oferta_vendedor(lancha text, data date, horario text, pessoas integer, comissao numeric)
returns uuid language plpgsql security definer set search_path to 'public' as $function$
declare v public.vendedores%rowtype; novo uuid; pr numeric;
begin
  select * into v from public.vendedores where user_id = auth.uid() and ativo;
  if v.user_id is null then raise exception 'vendedor'; end if;
  if data < (now() at time zone 'America/Sao_Paulo')::date then raise exception 'data'; end if;
  if horario not in ('manha','tarde','dia','noite') then raise exception 'horario'; end if;
  pr := public.preco_tabela(oferta_vendedor.lancha, oferta_vendedor.data, oferta_vendedor.horario);
  if pr > 0 then pr := public._teto_comissao_manual(pr); else pr := 1500; end if; -- teto da comissão (sem preço de tabela: R$ 1.500)
  if comissao is null or comissao < 0 or comissao > pr then raise exception 'comissao'; end if;
  if (select count(*) from public.ofertas o where o.vendedor = v.user_id and o.criado_em > now() - interval '1 day') >= 200 then raise exception 'muitos'; end if;
  insert into public.ofertas (lancha, data, horario, pessoas, valor, criado_por, vendedor, comissao)
    values (oferta_vendedor.lancha, oferta_vendedor.data, oferta_vendedor.horario, nullif(oferta_vendedor.pessoas, 0), null, v.user_id, v.user_id, round(oferta_vendedor.comissao))
    returning id into novo;
  return novo;
end $function$;

create or replace function public.meus_clientes_venda()
returns table(nome text, telefone text, email text, ultimo timestamp with time zone)
language sql stable security definer set search_path to 'public', 'auth' as $function$
  with me as (select user_id from vendedores where user_id = auth.uid() and ativo),
  x as (
    -- clientes com conta ligados a ele, ou com pedido com ele
    select c.nome, c.whatsapp tel, u.email::text em, coalesce(cv.ate - interval '24 months', c.criado_em) quando
      from cliente_vendedor cv join me on me.user_id = cv.vendedor join clientes c on c.user_id = cv.cliente join auth.users u on u.id = c.user_id
      where cv.ate > now()
    union all
    select c.nome, c.whatsapp, u.email::text, p.criado_em
      from pedidos p join me on me.user_id = p.vendedor join clientes c on c.user_id = p.cliente join auth.users u on u.id = c.user_id
    union all
    -- vendas que ele lançou no "Vender"
    select q.nome, q.telefone, q.email, q.criado_em from consultas q join me on me.user_id = q.vendedor
  ),
  y as (select *, right(regexp_replace(coalesce(tel, ''), '\D', '', 'g'), 11) k from x where coalesce(btrim(nome), '') <> '' and length(regexp_replace(coalesce(tel, ''), '\D', '', 'g')) >= 10)
  select nome, tel, em, quando from (select distinct on (k) nome, tel, em, quando from y
  where not public.e_equipe(coalesce((select c.user_id from clientes c where right(regexp_replace(coalesce(c.whatsapp,''), '\D', '', 'g'), 11) = y.k limit 1), '00000000-0000-0000-0000-000000000000'::uuid))
  order by k, quando desc) z
  order by quando desc  -- os mais recentes primeiro
  limit 500;
$function$;

-- redução da comissão da Búzios: continua fora para quem dá desconto pelo QR (o desconto já sai da comissão da Búzios)
create or replace function public.definir_bz_vendedor(uid uuid, pct integer)
returns integer language plpgsql security definer set search_path to 'public' as $function$
declare pa boolean;
begin
  if not e_admin() then raise exception 'Só o administrador'; end if;
  select parceiro into pa from vendedores where user_id = uid;
  if not found then raise exception 'Não é vendedor'; end if;
  if pa then raise exception 'Quem dá desconto pelo QR Code não usa essa opção (o desconto já sai da comissão da Búzios)'; end if;
  if pct is null or pct < 10 or pct > 100 or pct % 10 <> 0 then raise exception 'Escolha de 10%% a 100%%, de 10 em 10'; end if;
  update vendedores set bz_pct = pct where user_id = uid;
  return pct;
end $function$;

-- avisos: quem trouxe é sempre "vendedor <empresa ou nome>"
create or replace function public.origem_reserva(p_pedido bigint DEFAULT NULL::bigint, p_bloqueio bigint DEFAULT NULL::bigint, p_consulta bigint DEFAULT NULL::bigint)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $function$
declare
  pd public.pedidos%rowtype; b public.bloqueios%rowtype; c public.consultas%rowtype; vend uuid; quem uuid; v_nome text; do_site boolean := false;
begin
  if p_consulta is not null then
    select * into c from public.consultas where id = p_consulta;
    if c.id is null then return null; end if;
    vend := c.vendedor; quem := c.criado_por;
    if vend is null and quem is null then return jsonb_build_object('tipo', 'site'); end if;
  else
    if p_pedido is not null then select * into pd from public.pedidos where id = p_pedido; end if;
    if pd.id is null and p_bloqueio is not null then select * into pd from public.pedidos where bloqueio_id = p_bloqueio order by id desc limit 1; end if;
    select * into b from public.bloqueios where id = coalesce(p_bloqueio, pd.bloqueio_id);
    if pd.id is null and b.id is null then return null; end if;
    do_site := pd.id is not null and (b.id is null or pd.criado_em < b.criado_em - interval '1 minute');
    vend := coalesce(pd.vendedor, (select vendedor from public.vendas_manuais where bloqueio_id = b.id));
    if pd.oferta is not null then
      select coalesce(o.vendedor, o.criado_por) into quem from public.ofertas o where o.id::text = pd.oferta::text;
    end if;
    if quem is null and not do_site then quem := coalesce(b.trazido_por, b.criado_por); end if;
  end if;
  if vend is not null and exists (select 1 from public.admins where user_id = vend) then quem := vend; vend := null; end if;
  if vend is null and quem is not null and not exists (select 1 from public.admins where user_id = quem)
     and exists (select 1 from public.vendedores where user_id = quem) then vend := quem; end if;
  if vend is not null then
    v_nome := coalesce(nullif(trim((select empresa from public.vendedores where user_id = vend)), ''),
                       nullif(trim((select nome from public.perfis where user_id = vend)), ''),
                       nullif(trim((select nome from public.clientes where user_id = vend)), ''),
                       (select codigo from public.vendedores where user_id = vend));
    return jsonb_build_object('tipo', 'vendedor', 'nome', v_nome); -- parceiro e vendedor unificados (2026-12-06)
  end if;
  if quem is not null and exists (select 1 from public.papeis_painel where user_id = quem and papel = 'operador') then return jsonb_build_object('tipo', 'lucas'); end if;
  if quem is not null and exists (select 1 from public.admins where user_id = quem) then return jsonb_build_object('tipo', 'painel'); end if;
  if quem is not null and exists (select 1 from public.donos where user_id = quem) then
    v_nome := coalesce(nullif(trim((select nome from public.perfis where user_id = quem)), ''), nullif(trim((select nome from public.clientes where user_id = quem)), ''));
    return jsonb_build_object('tipo', 'dono', 'nome', v_nome);
  end if;
  if do_site or (pd.id is not null and quem = pd.cliente) then return jsonb_build_object('tipo', 'site'); end if;
  return null;
end $function$;

-- painel (cliente do vendedor): empresa para todos; % é a do vendedor (teto_pct)
create or replace function public.vendedor_do_cliente(tel text)
returns table(codigo text, nome text, empresa text, parceiro boolean, pct numeric, primeiro boolean)
language sql stable security definer set search_path to 'public' as $function$
  with d as (select public._dig(tel) t),
  x as (
    select cv.vendedor, cl.user_id cliente, 1 ordem from clientes cl join cliente_vendedor cv on cv.cliente = cl.user_id, d
      where length(d.t) >= 10 and right(public._dig(cl.whatsapp), 10) = right(d.t, 10) and cv.ate > now()
    union all
    select l.vendedor, null::uuid, 2 from vendedor_leads l, d
      where length(d.t) >= 10 and right(l.telefone, 10) = right(d.t, 10) and l.concluido_em is null
        and l.criado_em > now() - interval '24 months' and (l.origem <> 'link' or l.wa_ok_em is not null))
  select v.codigo,
    coalesce(p.nome, c.nome, f.nome, (select m.nome from marinheiros m where m.user_id = v.user_id limit 1), v.codigo),
    nullif(btrim(v.empresa), ''), coalesce(v.parceiro, false),
    coalesce(v.teto_pct, (v.pcts->>'alta')::numeric, 3),
    coalesce(v.parceiro, false) and not exists (select 1 from pedidos pd where pd.cliente = x.cliente and pd.vendedor = v.user_id and pd.status in ('pendente', 'aprovado'))
  from x join vendedores v on v.user_id = x.vendedor and v.ativo
    left join perfis p on p.user_id = v.user_id left join clientes c on c.user_id = v.user_id left join freelancers f on f.user_id = v.user_id
  where public.painel_le()
  order by x.ordem limit 1;
$function$;
