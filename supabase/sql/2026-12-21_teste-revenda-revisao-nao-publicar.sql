-- TESTE (não publicar): aplica a revisão e roda cenários fictícios; termina em erro de propósito, nada fica gravado.
begin;
-- Revenda da data: correções da revisão independente (Rodrigo 21/12/2026, "revisa todo esse sistema agora").
--  1) dono nunca recebe duas vezes: o que ele já recebeu pelo pedido antigo inclui a divisão do Asaas (split), e o repasse
--     reduzido do comprador não volta ao valor cheio se outro fluxo recalcular (gatilho zzz_revenda_repasse)
--  2) o próprio cliente remarcando a mesma data não conta como venda (nem por conta do app nem pelo telefone)
--  3) passeio movido para a data (criado antes) também conta como venda; só não conta o que foi criado depois do prazo
--  4) uma revenda com erro não trava as outras (rodada por linha)
--  5) aviso "a data não foi vendida" no chat (revenda_fim) e colunas de controle dos avisos e do estorno
--  6) idioma pelo DDI: +1, Chile, Espanha etc. não caem mais em português
alter table public.revendas add column if not exists aviso_venda_em timestamptz;
alter table public.revendas add column if not exists aviso_fim_em timestamptz;
alter table public.revendas add column if not exists estorno_claim_em timestamptz;
alter table public.revendas add column if not exists repasse_desconto numeric(10,2);
-- a revenda que já existe (Miss Bardot 07/01) recebeu só o chat: o celular e o e-mail saem na próxima rodada
-- (as revendas marcadas pelo painel daqui em diante também avisam pela rodada, uma vez só)

create or replace function public._idioma_tel(tel text)
 returns text
 language sql
 immutable
as $function$
  select case
    when d = '' or d like '55%' then 'pt'
    when d ~ '^(54|56|57|58|51|52|53|34|591|593|595|598|502|503|504|505|506|507)' then 'es'
    when length(d) <= 11 and d !~ '^1' then 'pt'
    else 'en' end
  from (select regexp_replace(coalesce(tel, ''), '\D', '', 'g') as d) x
$function$;
revoke execute on function public._idioma_tel(text) from public, anon, authenticated;
grant execute on function public._idioma_tel(text) to service_role;

create or replace function public._credito_chat(c creditos, acao text)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare cv bigint; nm text; v text; tx text; lg text; rv boolean := coalesce(current_setting('app.credito_revenda', true), '') = '1';
begin
  if c.cliente is null or not exists (select 1 from public.clientes where user_id = c.cliente) then return; end if;
  insert into public.conversas (tipo, cliente) values ('suporte', c.cliente) on conflict (cliente) where tipo = 'suporte' do nothing;
  select id into cv from public.conversas where tipo = 'suporte' and cliente = c.cliente;
  select nome into nm from public.lanchas where slug = c.lancha;
  nm := coalesce(nm, c.lancha);
  v := 'R$ ' || trim(to_char(c.valor, case when c.valor = trunc(c.valor) then 'FM999G999' else 'FM999G999D00' end));
  v := translate(v, ',.', '.,');
  lg := public._idioma_tel(coalesce((select whatsapp from public.clientes where user_id = c.cliente), c.telefone));
  if acao = 'novo' and rv then
    tx := case lg
      when 'en' then format('Your date on %s (%s) is now up for sale. Meanwhile, the deposit you paid is a %s credit in your account. If someone else books the same boat, date and time, we refund the full amount to you and the credit is closed. If not, the credit stays valid on %s until %s.', nm, to_char(c.origem_data, 'DD/MM/YYYY'), v, nm, to_char(c.valido_ate, 'DD/MM/YYYY'))
      when 'es' then format('Tu fecha en la %s (%s) quedó a la venta. Mientras tanto, la seña que pagaste es un crédito de %s en tu cuenta. Si otra persona reserva la misma lancha, fecha y horario, te devolvemos el valor completo y el crédito se cierra. Si no, el crédito sigue valiendo en la %s hasta el %s.', nm, to_char(c.origem_data, 'DD/MM/YYYY'), v, nm, to_char(c.valido_ate, 'DD/MM/YYYY'))
      else format('A sua data na %s (%s) foi colocada à venda. Enquanto isso, o sinal que você pagou fica como crédito de %s na sua conta. Se outra pessoa reservar a mesma lancha, data e horário, devolvemos o valor inteiro para você e o crédito é encerrado. Se não, o crédito continua valendo na %s até %s.', nm, to_char(c.origem_data, 'DD/MM/YYYY'), v, nm, to_char(c.valido_ate, 'DD/MM/YYYY')) end;
  elsif acao = 'revendida' then
    tx := case lg
      when 'en' then format('Good news: your date on %s (%s) was booked by someone else. Your %s credit was closed and the full amount you paid is being refunded to you.', nm, to_char(c.origem_data, 'DD/MM/YYYY'), v)
      when 'es' then format('Buena noticia: otra persona reservó tu fecha en la %s (%s). Tu crédito de %s se cerró y te estamos devolviendo el valor completo que pagaste.', nm, to_char(c.origem_data, 'DD/MM/YYYY'), v)
      else format('Boa notícia: a sua data na %s (%s) foi reservada por outra pessoa. O seu crédito de %s foi encerrado e o valor inteiro que você pagou está sendo devolvido para você.', nm, to_char(c.origem_data, 'DD/MM/YYYY'), v) end;
  elsif acao = 'revenda_fim' then
    tx := case lg
      when 'en' then format('The resale period for your date on %s (%s) ended without another booking. Your %s credit stays valid on %s until %s.', nm, to_char(c.origem_data, 'DD/MM/YYYY'), v, nm, to_char(c.valido_ate, 'DD/MM/YYYY'))
      when 'es' then format('El plazo de reventa de tu fecha en la %s (%s) terminó sin otra reserva. Tu crédito de %s sigue valiendo en la %s hasta el %s.', nm, to_char(c.origem_data, 'DD/MM/YYYY'), v, nm, to_char(c.valido_ate, 'DD/MM/YYYY'))
      else format('O prazo de revenda da sua data na %s (%s) terminou sem outra reserva. O seu crédito de %s continua valendo na %s até %s.', nm, to_char(c.origem_data, 'DD/MM/YYYY'), v, nm, to_char(c.valido_ate, 'DD/MM/YYYY')) end;
  elsif acao = 'novo' then
    tx := format('O sinal que você pagou virou um crédito de %s para usar na %s até %s. Quando escolher a nova data, é só chamar a gente aqui no chat ou no WhatsApp. O crédito também aparece em Meus passeios.', v, nm, to_char(c.valido_ate, 'DD/MM/YYYY'));
  else
    tx := format('O seu crédito de %s na %s foi encerrado. Qualquer dúvida, fale com a gente aqui.', v, nm);
  end if;
  -- o app mostra a mensagem no idioma de quem lê, pelo código em "sistema" (revenda/revendida levam também a data do passeio)
  insert into public.mensagens (conversa, autor, texto, sistema) values (cv, null, tx,
    'credito:' || case when acao = 'novo' and rv then 'revenda' else acao end || ':' || c.valor || ':' || c.lancha || ':' || c.valido_ate
    || case when acao in ('revendida', 'revenda_fim') or (acao = 'novo' and rv) then ':' || coalesce(c.origem_data::text, '') else '' end);
  update public.conversas set ultima_em = now(), ultima_msg = left(tx, 80), encerrada_em = null where id = cv;
exception when others then null; -- o aviso no chat nunca impede o crédito
end $function$;
revoke execute on function public._credito_chat(creditos, text) from public, anon, authenticated;
grant execute on function public._credito_chat(creditos, text) to service_role;

-- o mesmo cliente do crédito (conta do app ou os últimos 10 dígitos do telefone)
create or replace function public._revenda_mesmo_cliente(cid bigint, bid bigint)
 returns boolean
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select exists (
    select 1 from public.creditos c, public.anotacoes a
     where c.id = cid and a.bloqueio_id = bid
       and ((c.cliente is not null and a.cliente_conta = c.cliente)
         or (length(regexp_replace(coalesce(c.telefone, ''), '\D', '', 'g')) >= 8
             and right(regexp_replace(coalesce(c.telefone, ''), '\D', '', 'g'), 10) = right(regexp_replace(coalesce(a.telefone, ''), '\D', '', 'g'), 10))))
$function$;
revoke execute on function public._revenda_mesmo_cliente(bigint, bigint) from public, anon, authenticated;
grant execute on function public._revenda_mesmo_cliente(bigint, bigint) to service_role;

-- comprador: outro cliente com sinal pago na mesma lancha/data, mesmo horário ou diária. Não precisa ter sido criado depois de a
-- data ir à venda (passeio movido para a data conta): antes disso o horário estava ocupado pelo passeio antigo, então nada igual
-- ou diária podia existir. Criado depois do prazo não conta.
create or replace function public._revenda_comprador(rid bigint)
 returns bigint
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select xb.id
    from public.revendas r
    join public.bloqueios xb on xb.lancha = r.lancha and xb.data = r.data and xb.revenda is null
    join public.anotacoes a on a.bloqueio_id = xb.id
   where r.id = rid
     and xb.criado_em <= r.ate
     and a.origem = 'buzios' and coalesce(a.sinal, 0) > 0
     and (xb.horario = r.horario or xb.horario = 'dia')
     and not public._revenda_mesmo_cliente(r.credito_id, xb.id)
   order by xb.criado_em limit 1
$function$;
revoke execute on function public._revenda_comprador(bigint) from public, anon, authenticated;
grant execute on function public._revenda_comprador(bigint) to service_role;

create or replace function public._revenda_conferir(rid bigint)
 returns text
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare r public.revendas; c public.creditos; x record; pn public.pedidos; ja numeric; novo numeric; aj text;
begin
  select * into r from revendas where id = rid for update;
  if r.id is null or r.status <> 'ativa' then return null; end if;
  select * into c from creditos where id = r.credito_id for update;
  -- o cliente usou o crédito (remarcou) ou o Rodrigo removeu: não tem mais o que devolver
  if c.id is null or c.usado_em is not null or c.removido_em is not null then
    update revendas set status = 'cancelada', obs = concat_ws(' · ', obs, case when c.usado_em is not null then 'cliente usou o crédito' else 'crédito removido' end) where id = rid;
    return 'cancelada';
  end if;
  select xb.id, xb.horario into x from bloqueios xb where xb.id = public._revenda_comprador(rid);
  if x.id is not null then
    select * into pn from pedidos where bloqueio_id = x.id and status = 'aprovado' order by id desc limit 1;
    -- líquido do dono não muda: o que ele já recebeu pelo pedido antigo (saldo ou divisão do Asaas) sai do repasse do novo
    select coalesce((select sum(valor) from repasses_pp where pedido = r.pedido_orig), 0)
         + coalesce((select sum(repasse) from pagamentos_asaas where pedido = r.pedido_orig and pago_em is not null
                        and wallet_id is not null and coalesce(repasse, 0) > 0), 0) into ja;
    if ja > 0 and pn.id is not null then
      if exists (select 1 from repasses_pp where pedido = pn.id)
         or exists (select 1 from pagamentos_asaas where pedido = pn.id and pago_em is not null and wallet_id is not null and coalesce(repasse, 0) > 0) then
        aj := format('ATENÇÃO: o dono já tinha recebido %s pelo pedido %s e também recebeu pelo pedido novo %s', ja, r.pedido_orig, pn.id);
      elsif pn.repasse_dono is null then
        aj := format('ATENÇÃO: o dono já recebeu %s pelo pedido %s e o pedido novo %s está sem repasse definido: desconte %s', ja, r.pedido_orig, pn.id, ja);
      else
        novo := greatest(round(pn.repasse_dono - ja, 2), 0);
        aj := format('dono já recebeu %s pelo pedido %s; repasse do pedido %s de %s para %s', ja, r.pedido_orig, pn.id, pn.repasse_dono, novo);
        update pedidos set repasse_dono = novo, atualizado_em = now() where id = pn.id;
      end if;
    elsif ja > 0 then
      aj := format('ATENÇÃO: o dono já recebeu %s pelo pedido %s e o cliente novo foi lançado sem pedido no site: conferir o repasse', ja, r.pedido_orig);
    elsif pn.id is not null then
      aj := format('dono não tinha recebido pelo pedido antigo; recebe pelo pedido %s', pn.id);
    else
      aj := 'dono não tinha recebido pelo pedido antigo; cliente novo lançado sem pedido no site';
    end if;
    update creditos set removido_em = now(), obs = concat_ws(' · ', obs, 'revendido em ' || to_char(now() at time zone 'America/Sao_Paulo', 'DD/MM HH24:MI'))
     where id = c.id returning * into c;
    perform public._credito_chat(c, 'revendida');
    update revendas set status = 'vendida', comprador_bloqueio = x.id, comprador_pedido = pn.id, vendida_em = now(), repasse_ajuste = aj,
                        repasse_desconto = case when ja > 0 then ja end
     where id = rid;
    return 'vendida';
  end if;
  if now() > r.ate then
    update revendas set status = 'expirada' where id = rid;
    perform public._credito_chat(c, 'revenda_fim');
    return 'expirada';
  end if;
  -- vendeu só parte (ex.: revenda da diária e o cliente novo pagou só a manhã): não devolve sozinho, avisa o Rodrigo uma vez
  if r.parcial_avisado_em is null and exists (
       select 1 from bloqueios xb join anotacoes a on a.bloqueio_id = xb.id
        where xb.lancha = r.lancha and xb.data = r.data and xb.revenda is null
          and xb.criado_em <= r.ate and a.origem = 'buzios' and coalesce(a.sinal, 0) > 0
          and choca_horario(xb.horario, r.horario)
          and not public._revenda_mesmo_cliente(r.credito_id, xb.id)) then
    return 'parcial';
  end if;
  return null;
end $function$;
revoke execute on function public._revenda_conferir(bigint) from public, anon, authenticated;
grant execute on function public._revenda_conferir(bigint) to service_role;

-- uma revenda com erro não trava as outras: cada uma na sua transação interna, erro volta na lista
create or replace function public.revendas_conferir()
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare r record; res text; out jsonb := '[]'::jsonb;
begin
  for r in select id from revendas where status = 'ativa' order by id loop
    begin
      res := public._revenda_conferir(r.id);
      if res is not null then out := out || jsonb_build_object('id', r.id, 'mudou', res); end if;
    exception when others then
      out := out || jsonb_build_object('id', r.id, 'mudou', 'erro', 'erro', left(sqlerrm, 200));
    end;
  end loop;
  return out;
end $function$;
revoke execute on function public.revendas_conferir() from public, anon, authenticated;
grant execute on function public.revendas_conferir() to service_role;

-- trava no repasse: o pedido antigo nunca é pago; o comprador espera a conferência; e o comprador de uma revenda vendida
-- (dono já recebeu pelo antigo) nunca recebe mais do que o repasse reduzido
create or replace function public._revenda_trava_repasse()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare p public.pedidos;
begin
  if exists (select 1 from revendas where pedido_orig = new.pedido) then
    raise exception 'REVENDA: pedido % foi para revenda, sem repasse ao dono', new.pedido using errcode = 'P0001';
  end if;
  select * into p from pedidos where id = new.pedido;
  if exists (select 1 from revendas r where r.status = 'ativa' and r.lancha = p.lancha and r.data = p.data
               and public._revenda_comprador(r.id) = p.bloqueio_id) then
    raise exception 'REVENDA: pedido % comprou uma data em revenda; o repasse espera a conferência', new.pedido using errcode = 'P0001';
  end if;
  return new;
end $function$;
revoke execute on function public._revenda_trava_repasse() from public, anon, authenticated;

-- repasse do comprador recalculado por outro fluxo (alterar pedido, trocar horário: repasse_dono volta a null e o tg_repasse_auto
-- preenche o valor cheio, na mesma atualização): toda subida do repasse do comprador desconta de novo o que o dono já recebeu
-- pelo pedido antigo. Baixar o repasse fica como foi pedido. Já pago ao dono: não mexe.
create or replace function public._revenda_repasse_comprador()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare d numeric;
begin
  if new.repasse_dono is null or (old.repasse_dono is not null and new.repasse_dono <= old.repasse_dono) then return new; end if;
  select max(repasse_desconto) into d from revendas where comprador_pedido = new.id and status = 'vendida' and repasse_desconto > 0;
  if d is null or exists (select 1 from repasses_pp where pedido = new.id) then return new; end if;
  new.repasse_dono := greatest(round(new.repasse_dono - d, 2), 0);
  return new;
end $function$;
revoke execute on function public._revenda_repasse_comprador() from public, anon, authenticated;
drop trigger if exists zzz_revenda_repasse on public.pedidos;
create trigger zzz_revenda_repasse before update of repasse_dono on public.pedidos for each row execute function public._revenda_repasse_comprador();

do $t$
declare out text := ''; adm uuid := 'e3e83739-cdbc-4b02-b5b2-a6f8b1fd9952';
  u1 uuid := gen_random_uuid(); u4 uuid := gen_random_uuid();
  b bigint; p bigint; cid bigint; nb bigint; np bigint; res jsonb; d1 date := date '2027-03-09'; r record;
begin
  perform set_config('request.jwt.claims', json_build_object('sub', adm, 'role', 'authenticated')::text, true);
  insert into auth.users (id, instance_id, aud, role, email) values
    (u1, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'teste-rv1@exemplo.invalid'),
    (u4, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'teste-rv4@exemplo.invalid');
  insert into public.clientes (user_id, nome, whatsapp, aceite_em) values
    (u1, 'Teste Revenda PT', '+55 21 90000-0001', now()), (u4, 'Comprador Teste', '+55 21 90000-0004', now())
  on conflict (user_id) do update set nome = excluded.nome, whatsapp = excluded.whatsapp;
  perform set_config('app.auto_op', '1', true);

  out := out || format(E'K idioma: us=%s cl=%s es=%s ar=%s br=%s pt_local=%s\n', _idioma_tel('+1 305 555 0100'), _idioma_tel('+56 9 1234 5678'), _idioma_tel('+34 612 345 678'), _idioma_tel('+54 9 11 0000-0001'), _idioma_tel('+55 21 99999-0000'), _idioma_tel('21 99999-0000'));

  -- A) midas manhã, dono recebeu pela DIVISÃO do Asaas (split); comprador manhã
  insert into bloqueios (lancha, data, horario) values ('midas', d1, 'manha') returning id into b;
  insert into anotacoes (bloqueio_id, origem, cliente, telefone, pessoas, valor, sinal, cliente_conta) values (b, 'buzios', 'Teste Revenda PT', '+55 21 90000-0001', 6, 2000, 1000, u1);
  insert into pedidos (cliente, lancha, data, horario, pessoas, status, bloqueio_id, sinal_valor, preco_base, repasse_dono) values (u1, 'midas', d1, 'manha', 6, 'aprovado', b, 1000, 2000, 700) returning id into p;
  begin
    insert into pagamentos_asaas (pedido, metodo, asaas_id, valor, sinal, repasse, wallet_id, status, pago_em) values (p, 'pix', 'pay_teste_rv_' || p, 1000, 1000, 700, 'wallet-teste', 'RECEIVED', now());
  exception when others then out := out || format(E'A0 insert pagamentos_asaas: %s\n', sqlerrm); end;
  cid := virar_credito_revenda(b, (current_date + 365), null);
  -- F) o próprio cliente remarca a mesma data (conta do app) -> não é venda
  insert into bloqueios (lancha, data, horario) values ('midas', d1, 'manha') returning id into nb;
  insert into anotacoes (bloqueio_id, origem, cliente, telefone, pessoas, valor, sinal, cliente_conta) values (nb, 'buzios', 'Teste Revenda PT', '', 6, 2000, 1000, u1);
  res := revendas_conferir();
  out := out || format(E'F1 mesmo cliente (conta): %s revenda=%s\n', res, (select status from revendas where credito_id=cid));
  update anotacoes set cliente_conta = null, telefone = '(21) 90000-0001' where bloqueio_id = nb;
  res := revendas_conferir();
  out := out || format(E'F2 mesmo cliente (telefone): %s revenda=%s\n', res, (select status from revendas where credito_id=cid));
  delete from bloqueios where id = nb;
  -- G) passeio de outro cliente MOVIDO para a data (criado antes da revenda)
  insert into bloqueios (lancha, data, horario) values ('midas', d1, 'manha') returning id into nb;
  update bloqueios set criado_em = now() - interval '3 days' where id = nb;
  insert into anotacoes (bloqueio_id, origem, cliente, telefone, pessoas, valor, sinal, cliente_conta) values (nb, 'buzios', 'Comprador Teste', '+55 21 90000-0004', 6, 2000, 1000, u4);
  insert into pedidos (cliente, lancha, data, horario, pessoas, status, bloqueio_id, sinal_valor, preco_base, repasse_dono) values (u4, 'midas', d1, 'manha', 6, 'aprovado', nb, 1000, 2000, 900) returning id into np;
  res := revendas_conferir();
  select * into r from revendas where credito_id = cid;
  out := out || format(E'G1 movido conta: %s revenda=%s desconto=%s repasse_comprador=%s ajuste=%s\n', res, r.status, r.repasse_desconto, (select repasse_dono from pedidos where id=np), r.repasse_ajuste);
  -- H) outro fluxo recalcula o repasse do comprador (sobe para 1000): desconta de novo; baixar fica como pedido
  update pedidos set repasse_dono = 1000 where id = np;
  out := out || format(E'H1 recalculo 1000 -> %s\n', (select repasse_dono from pedidos where id=np));
  update pedidos set repasse_dono = null where id = np;
  out := out || format(E'H2 null -> %s\n', (select repasse_dono from pedidos where id=np));
  update pedidos set repasse_dono = 950 where id = np;
  out := out || format(E'H3 null->950 -> %s\n', (select repasse_dono from pedidos where id=np));
  update pedidos set repasse_dono = 100 where id = np;
  out := out || format(E'H4 baixar para 100 -> %s\n', (select repasse_dono from pedidos where id=np));

  -- J) prazo passou: expirada + chat revenda_fim
  insert into bloqueios (lancha, data, horario) values ('jc-pescador-buzios', d1, 'tarde') returning id into b;
  insert into anotacoes (bloqueio_id, origem, cliente, telefone, pessoas, valor, sinal, cliente_conta) values (b, 'buzios', 'Teste Revenda PT', '+55 21 90000-0001', 4, 1000, 500, u1);
  cid := virar_credito_revenda(b, (current_date + 365), null);
  update revendas set ate = now() - interval '1 minute' where credito_id = cid;
  res := revendas_conferir();
  out := out || format(E'J1 prazo: %s revenda=%s credito_aberto=%s chat=%s | %s\n', res, (select status from revendas where credito_id=cid), (select removido_em is null from creditos where id=cid),
    (select sistema from mensagens m join conversas c on c.id=m.conversa where c.cliente=u1 order by m.id desc limit 1), (select left(texto, 70) from mensagens m join conversas c on c.id=m.conversa where c.cliente=u1 order by m.id desc limit 1));
  out := out || format(E'R1 revenda real 377: status=%s aviso_venda_em=%s\n', (select status from revendas where bloqueio_orig=377), (select aviso_venda_em from revendas where bloqueio_orig=377));
  out := out || format(E'T gatilhos pedidos (ordem): %s\n', (select string_agg(tgname, ',' order by tgname) from pg_trigger where tgrelid='public.pedidos'::regclass and not tgisinternal and tgname ~ 'repasse'));
  raise exception 'RESULTADO%', E'\n' || out;
end $t$;
