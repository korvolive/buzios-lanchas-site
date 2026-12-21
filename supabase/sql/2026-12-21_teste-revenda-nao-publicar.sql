-- TESTE da revenda (21/12/2026): aplica o SQL da revenda e roda cenários fictícios DENTRO de uma transação que sempre falha no fim
-- (raise exception com o resultado), então nada fica gravado. Não tem a linha de publicar automático; roda só pelo botão do workflow.
begin;
-- Revenda automática da data (Rodrigo 21/12/2026). Cliente que já pagou o sinal pede para cancelar fora do prazo da política.
-- No painel, "Virar crédito" ganhou a opção "Colocar a data à venda" (só com 7 dias ou mais até o passeio):
--  1) o sinal vira crédito no app do cliente (como já era) e o passeio sai da agenda: a data fica livre no site, para o Lucas,
--     vendedores e donos (o pedido antigo é cancelado com motivo 'revenda', então não trava ninguém);
--  2) se outra pessoa pagar o sinal da MESMA lancha, na MESMA data e no MESMO horário (ou a diária, que cobre o dia todo)
--     até 2 dias antes do passeio, a revenda vira "vendida": o crédito é encerrado e a função asaas devolve tudo o que o
--     primeiro cliente pagou, sem taxa nenhuma, e avisa o Rodrigo. Pago por fora do Asaas (Pix direto, PayPal): o Rodrigo é
--     avisado para devolver à mão;
--  3) o líquido do dono não muda: se ele já recebeu pelo pedido antigo, o repasse do pedido novo desconta o que ele já recebeu
--     (só a diferença, se houver); se ainda não recebeu, recebe pelo pedido novo, uma vez só;
--  4) não vendeu até 2 dias antes: a revenda vira "expirada", o cliente continua com o crédito (política normal) e o Rodrigo
--     é avisado. O cliente usou o crédito ou o Rodrigo removeu: a revenda é cancelada.
-- Também: o antigo status "Em revenda" (passeio continua na agenda) não trava mais o pagamento do cliente novo.
-- Idempotente.

-- ---------------------------------------------------------------------------------------------------------------
-- 1. tabela das revendas
create table if not exists public.revendas (
  id bigserial primary key,
  credito_id bigint not null,
  bloqueio_orig bigint,
  pedido_orig bigint,
  lancha text not null,
  data date not null,
  horario text not null,
  valor numeric not null,
  marcada_em timestamptz not null default now(),
  marcada_por uuid,
  ate timestamptz not null,
  status text not null default 'ativa' check (status in ('ativa', 'vendida', 'expirada', 'cancelada')),
  comprador_bloqueio bigint,
  comprador_pedido bigint,
  vendida_em timestamptz,
  repasse_ajuste text,
  estorno text,
  estorno_valor numeric,
  estorno_em timestamptz,
  estorno_tentativas integer not null default 0,
  avisado_em timestamptz,
  parcial_avisado_em timestamptz,
  obs text
);
create unique index if not exists revendas_um_credito on public.revendas (credito_id);
create index if not exists revendas_vaga on public.revendas (lancha, data) where status = 'ativa';
alter table public.revendas enable row level security;
drop policy if exists "revendas: admin ve" on public.revendas;
create policy "revendas: admin ve" on public.revendas for select to authenticated using (public.e_admin());
revoke all on public.revendas from anon, authenticated;
grant select on public.revendas to authenticated;
grant all on public.revendas to service_role;
grant usage, select on sequence public.revendas_id_seq to service_role;
drop trigger if exists zz_auditar on public.revendas;
create trigger zz_auditar after insert or delete or update on public.revendas for each row execute function public._auditar();

-- chave para desligar o estorno automático (vira simulação + aviso ao Rodrigo)
alter table public.asaas_config add column if not exists revenda_estorno_auto boolean not null default true;

-- ---------------------------------------------------------------------------------------------------------------
-- 2. idioma do cliente pelo DDI do WhatsApp (mensagens do chat do app em PT/EN/ES)
create or replace function public._idioma_tel(tel text)
 returns text
 language sql
 immutable
as $function$
  select case
    when d = '' or d like '55%' or length(d) <= 11 then 'pt'
    when d ~ '^(54|56|57|58|51|52|53|34|591|593|595|598|502|503|504|505|506|507)' then 'es'
    else 'en' end
  from (select regexp_replace(coalesce(tel, ''), '\D', '', 'g') as d) x
$function$;
revoke execute on function public._idioma_tel(text) from public, anon, authenticated;
grant execute on function public._idioma_tel(text) to service_role;

-- 3. mensagens do crédito no chat: revenda tem texto próprio (app.credito_revenda = '1') e o aviso de revendida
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
  elsif acao = 'novo' then
    tx := format('O sinal que você pagou virou um crédito de %s para usar na %s até %s. Quando escolher a nova data, é só chamar a gente aqui no chat ou no WhatsApp. O crédito também aparece em Meus passeios.', v, nm, to_char(c.valido_ate, 'DD/MM/YYYY'));
  else
    tx := format('O seu crédito de %s na %s foi encerrado. Qualquer dúvida, fale com a gente aqui.', v, nm);
  end if;
  -- o app mostra a mensagem no idioma de quem lê, pelo código em "sistema" (revenda/revendida levam também a data do passeio)
  insert into public.mensagens (conversa, autor, texto, sistema) values (cv, null, tx,
    'credito:' || case when acao = 'novo' and rv then 'revenda' else acao end || ':' || c.valor || ':' || c.lancha || ':' || c.valido_ate
    || case when acao = 'revendida' or (acao = 'novo' and rv) then ':' || coalesce(c.origem_data::text, '') else '' end);
  update public.conversas set ultima_em = now(), ultima_msg = left(tx, 80), encerrada_em = null where id = cv;
exception when others then null; -- o aviso no chat nunca impede o crédito
end $function$;

-- ---------------------------------------------------------------------------------------------------------------
-- 4. painel: virar crédito E colocar a data à venda (só o administrador, só com 7 dias ou mais até o passeio)
create or replace function public.virar_credito_revenda(bid bigint, ate date, v numeric default null)
 returns bigint
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare b public.bloqueios; a public.anotacoes; cid bigint; pid bigint; c public.creditos;
        hoje date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  if not public.e_admin() then raise exception 'Só o administrador coloca a data à venda'; end if;
  select * into b from public.bloqueios where id = bid;
  select * into a from public.anotacoes where bloqueio_id = bid;
  if b.id is null or a.bloqueio_id is null then raise exception 'Passeio não encontrado'; end if;
  if b.data < hoje + 7 then raise exception 'A revenda só vale com pelo menos 7 dias até o passeio'; end if;
  if a.grupo is not null then raise exception 'Passeio de grupo não entra na revenda'; end if;
  select p.id into pid from public.pedidos p where p.bloqueio_id = bid and p.status = 'aprovado' order by p.id desc limit 1;
  perform set_config('app.credito_revenda', '1', true);
  cid := public.virar_credito(bid, ate, v);  -- confere sinal pago, origem Búzios, apaga o passeio e cancela o pedido
  perform set_config('app.credito_revenda', '', true);
  select * into c from public.creditos where id = cid;
  update public.pedidos set motivo = 'revenda' where id = pid;
  insert into public.revendas (credito_id, bloqueio_orig, pedido_orig, lancha, data, horario, valor, marcada_por, ate)
  values (cid, bid, pid, b.lancha, b.data, b.horario, c.valor, auth.uid(),
          ((b.data - 2)::timestamp + time '23:59:59') at time zone 'America/Sao_Paulo');
  return cid;
end $function$;
revoke execute on function public.virar_credito_revenda(bigint, date, numeric) from public, anon;
grant execute on function public.virar_credito_revenda(bigint, date, numeric) to authenticated, service_role;

-- painel: revendas abertas e recentes (crédito em revenda, vendida, devolução)
create or replace function public.revendas_admin()
 returns setof public.revendas
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select * from public.revendas
   where public.e_admin() and (status = 'ativa' or coalesce(vendida_em, marcada_em) > now() - interval '60 days')
   order by (status = 'ativa') desc, data, id
   limit 200;
$function$;
revoke execute on function public.revendas_admin() from public, anon;
grant execute on function public.revendas_admin() to authenticated, service_role;

-- ---------------------------------------------------------------------------------------------------------------
-- 5. confere uma revenda: cliente novo com sinal pago na mesma lancha/data/horário (ou diária) -> vendida (encerra o crédito
--    e acerta o repasse do dono); passou do prazo -> expirada. Devolve o que mudou ('vendida', 'expirada', 'cancelada', 'parcial').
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
  -- comprador: outro passeio da Búzios na mesma lancha e data, com sinal pago, no mesmo horário ou na diária
  select xb.id, xb.horario into x
    from bloqueios xb join anotacoes a on a.bloqueio_id = xb.id
   where xb.lancha = r.lancha and xb.data = r.data and xb.revenda is null
     and xb.criado_em >= r.marcada_em and xb.criado_em <= r.ate
     and a.origem = 'buzios' and coalesce(a.sinal, 0) > 0
     and (xb.horario = r.horario or xb.horario = 'dia')
     and not exists (select 1 from creditos k where k.usado_bloqueio = xb.id and k.id = r.credito_id)
   order by xb.criado_em limit 1;
  if x.id is not null then
    select * into pn from pedidos where bloqueio_id = x.id and status = 'aprovado' order by id desc limit 1;
    -- líquido do dono não muda: se ele já recebeu (ou está recebendo) pelo pedido antigo, o novo só paga a diferença
    select sum(valor) into ja from repasses_pp where pedido = r.pedido_orig;
    if coalesce(ja, 0) > 0 and pn.id is not null then
      if exists (select 1 from repasses_pp where pedido = pn.id) then
        aj := format('ATENÇÃO: o dono já tinha recebido %s pelo pedido %s e também recebeu pelo pedido novo %s', ja, r.pedido_orig, pn.id);
      else
        novo := greatest(round(coalesce(pn.repasse_dono, 0) - ja, 2), 0);
        aj := format('dono já recebeu %s pelo pedido %s; repasse do pedido %s de %s para %s', ja, r.pedido_orig, pn.id, coalesce(pn.repasse_dono, 0), novo);
        update pedidos set repasse_dono = novo, atualizado_em = now() where id = pn.id;
      end if;
    elsif coalesce(ja, 0) > 0 then
      aj := format('ATENÇÃO: o dono já recebeu %s pelo pedido %s e o cliente novo foi lançado sem pedido no site: conferir o repasse', ja, r.pedido_orig);
    elsif pn.id is not null then
      aj := format('dono não tinha recebido pelo pedido antigo; recebe pelo pedido %s', pn.id);
    else
      aj := 'dono não tinha recebido pelo pedido antigo; cliente novo lançado sem pedido no site';
    end if;
    update creditos set removido_em = now(), obs = concat_ws(' · ', obs, 'revendido em ' || to_char(now() at time zone 'America/Sao_Paulo', 'DD/MM HH24:MI'))
     where id = c.id returning * into c;
    perform public._credito_chat(c, 'revendida');
    update revendas set status = 'vendida', comprador_bloqueio = x.id, comprador_pedido = pn.id, vendida_em = now(), repasse_ajuste = aj
     where id = rid;
    return 'vendida';
  end if;
  if now() > r.ate then
    update revendas set status = 'expirada' where id = rid;
    return 'expirada';
  end if;
  -- vendeu só parte (ex.: revenda da diária e o cliente novo pagou só a manhã): não devolve sozinho, avisa o Rodrigo uma vez
  if r.parcial_avisado_em is null and exists (
       select 1 from bloqueios xb join anotacoes a on a.bloqueio_id = xb.id
        where xb.lancha = r.lancha and xb.data = r.data and xb.revenda is null
          and xb.criado_em >= r.marcada_em and a.origem = 'buzios' and coalesce(a.sinal, 0) > 0
          and choca_horario(xb.horario, r.horario)) then
    return 'parcial';
  end if;
  return null;
end $function$;
revoke execute on function public._revenda_conferir(bigint) from public, anon, authenticated;
grant execute on function public._revenda_conferir(bigint) to service_role;

-- 6. todas as revendas ativas (a função asaas chama a cada 10 minutos, antes dos repasses)
create or replace function public.revendas_conferir()
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare r record; res text; out jsonb := '[]'::jsonb;
begin
  for r in select id from revendas where status = 'ativa' order by id loop
    res := public._revenda_conferir(r.id);
    if res is not null then out := out || jsonb_build_object('id', r.id, 'mudou', res); end if;
  end loop;
  return out;
end $function$;
revoke execute on function public.revendas_conferir() from public, anon, authenticated;
grant execute on function public.revendas_conferir() to service_role;

-- 7. trava no repasse ao dono: antes de pagar um pedido de uma vaga com revenda ativa, confere a revenda; se ela acertou o
--    repasse, esta rodada não paga (a próxima já usa o valor certo). Também nunca paga o pedido antigo de uma revenda.
create or replace function public._revenda_trava_repasse()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare p public.pedidos; r record; mudou boolean := false;
begin
  if exists (select 1 from revendas where pedido_orig = new.pedido) then
    raise exception 'REVENDA: pedido % foi para revenda, sem repasse ao dono', new.pedido using errcode = 'P0001';
  end if;
  select * into p from pedidos where id = new.pedido;
  for r in select id from revendas where status = 'ativa' and lancha = p.lancha and data = p.data and choca_horario(horario, p.horario) loop
    if public._revenda_conferir(r.id) = 'vendida' then mudou := true; end if;
  end loop;
  if mudou then
    raise exception 'REVENDA: repasse do pedido % acertado pela revenda, tenta na próxima rodada', new.pedido using errcode = 'P0001';
  end if;
  return new;
end $function$;
revoke execute on function public._revenda_trava_repasse() from public, anon, authenticated;
drop trigger if exists a_revenda_trava on public.repasses_pp;
create trigger a_revenda_trava before insert on public.repasses_pp for each row execute function public._revenda_trava_repasse();

-- ---------------------------------------------------------------------------------------------------------------
-- 8. antigo status "Em revenda" (passeio fica na agenda): o pedido "aprovado" desse passeio não ocupa mais a vaga do cliente
--    novo (confirmar pagamento, pré-reserva, Pix/PayPal, troca de data). Troca só o trecho "o.status = 'aprovado'".
create or replace function public._em_revenda(bid bigint)
 returns boolean
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select bid is not null and exists (select 1 from public.bloqueios b where b.id = bid and b.revenda is not null)
$function$;
revoke execute on function public._em_revenda(bigint) from public, anon, authenticated;
grant execute on function public._em_revenda(bigint) to service_role;

do $$
declare f text; d text; n text;
begin
  foreach f in array array['public.confirmar_pago(bigint)', 'public._pre_reserva_do_pedido(bigint)', 'public.pp_vaga(bigint, boolean)',
                           'public.pp_vaga_h(bigint, text)', 'public._vaga_pedido_em(bigint, date, text)'] loop
    begin
      d := pg_get_functiondef(f::regprocedure);
    exception when others then raise warning 'revenda: % não existe', f; continue;
    end;
    if position('_em_revenda' in d) > 0 then continue; end if;
    n := replace(d, 'o.status = ''aprovado''', '(o.status = ''aprovado'' and not public._em_revenda(o.bloqueio_id))');
    if n = d then raise warning 'revenda: % sem o trecho esperado', f; continue; end if;
    execute n;
  end loop;
end $$;

do $t$
declare out text := ''; adm uuid := 'e3e83739-cdbc-4b02-b5b2-a6f8b1fd9952';
  u1 uuid := gen_random_uuid(); u2 uuid := gen_random_uuid(); u3 uuid := gen_random_uuid(); u4 uuid := gen_random_uuid();
  b bigint; p bigint; cid bigint; rid bigint; nb bigint; np bigint; res jsonb; s text; d1 date := date '2027-03-09';
  r record;
begin
  perform set_config('request.jwt.claims', json_build_object('sub', adm, 'role', 'authenticated')::text, true);
  -- clientes fictícios (PT, EN, ES)
  insert into auth.users (id, instance_id, aud, role, email) values
    (u1, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'teste-rv1@exemplo.invalid'),
    (u2, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'teste-rv2@exemplo.invalid'),
    (u3, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'teste-rv3@exemplo.invalid'),
    (u4, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'teste-rv4@exemplo.invalid');
  insert into public.clientes (user_id, nome, whatsapp, aceite_em) values
    (u1, 'Teste Revenda PT', '+55 21 90000-0001', now()), (u2, 'Test Resale EN', '+44 7700 900001', now()),
    (u3, 'Prueba Reventa ES', '+54 9 11 0000-0001', now()), (u4, 'Comprador Teste', '+55 21 90000-0004', now())
  on conflict (user_id) do update set nome = excluded.nome, whatsapp = excluded.whatsapp;
  perform set_config('app.auto_op', '1', true);

  -- ===== A) parceiro (midas) manhã, dono JÁ recebeu; comprador manhã =====
  insert into bloqueios (lancha, data, horario) values ('midas', d1, 'manha') returning id into b;
  insert into anotacoes (bloqueio_id, origem, cliente, telefone, pessoas, valor, sinal, cliente_conta) values (b, 'buzios', 'Teste Revenda PT', '+55 21 90000-0001', 6, 2000, 1000, u1);
  insert into pedidos (cliente, lancha, data, horario, pessoas, status, bloqueio_id, sinal_valor, preco_base, repasse_dono) values (u1, 'midas', d1, 'manha', 6, 'aprovado', b, 1000, 2000, 700) returning id into p;
  alter table repasses_pp disable trigger a_revenda_trava;
  insert into repasses_pp (pedido, valor, comprovante, enviado_em) values (p, 700, 'asaas:teste', now());
  alter table repasses_pp enable trigger a_revenda_trava;
  cid := virar_credito_revenda(b, (current_date + 365), null);
  select * into r from revendas where credito_id = cid;
  out := out || format(E'A1 marcou: credito=%s valor=%s revenda=%s ate=%s pedido=%s/%s bloqueio_existe=%s\n', cid, r.valor, r.status, r.ate, (select status from pedidos where id=p), (select motivo from pedidos where id=p), exists(select 1 from bloqueios where id=b));
  out := out || format(E'A2 chat: %s | %s\n', (select sistema from mensagens m join conversas c on c.id=m.conversa where c.cliente=u1 order by m.id desc limit 1), (select left(texto, 60) from mensagens m join conversas c on c.id=m.conversa where c.cliente=u1 order by m.id desc limit 1));
  out := out || format(E'A3 vaga livre (pp-like): janela_livre=%s\n', (select livre from janela_livre('midas', d1, 'manha')));
  -- antes de vender: conferir não muda nada
  out := out || format(E'A4 conferir sem comprador: %s\n', revendas_conferir());
  -- comprador paga manhã
  insert into bloqueios (lancha, data, horario) values ('midas', d1, 'manha') returning id into nb;
  insert into anotacoes (bloqueio_id, origem, cliente, telefone, pessoas, valor, sinal, cliente_conta) values (nb, 'buzios', 'Comprador Teste', '+55 21 90000-0004', 6, 2000, 1000, u4);
  insert into pedidos (cliente, lancha, data, horario, pessoas, status, bloqueio_id, sinal_valor, preco_base, repasse_dono) values (u4, 'midas', d1, 'manha', 6, 'aprovado', nb, 1000, 2000, 700) returning id into np;
  -- repasse do comprador tenta sair antes do cron: a trava confere a revenda e bloqueia esta rodada
  begin
    insert into repasses_pp (pedido, valor, comprovante) values (np, 700, 'asaas:enviando');
    out := out || E'A5 ERRO: repasse do comprador passou\n';
  exception when others then out := out || format(E'A5 trava repasse: %s\n', sqlerrm);
  end;
  select * into r from revendas where credito_id = cid;
  out := out || format(E'A6 depois: revenda=%s comprador=%s/%s repasse_comprador=%s credito_removido=%s ajuste=%s\n', r.status, r.comprador_bloqueio=nb, r.comprador_pedido=np, (select repasse_dono from pedidos where id=np), (select removido_em is not null from creditos where id=cid), r.repasse_ajuste);
  out := out || format(E'A7 chat: %s | %s\n', (select sistema from mensagens m join conversas c on c.id=m.conversa where c.cliente=u1 order by m.id desc limit 1), (select left(texto, 60) from mensagens m join conversas c on c.id=m.conversa where c.cliente=u1 order by m.id desc limit 1));
  begin
    insert into repasses_pp (pedido, valor, comprovante) values (p, 700, 'asaas:x');
    out := out || E'A8 ERRO: repasse do pedido antigo passou\n';
  exception when others then out := out || format(E'A8 pedido antigo sem repasse: %s\n', sqlerrm);
  end;

  -- ===== B) Miss Bardot manhã, cliente EN; comprador fecha a diária =====
  insert into bloqueios (lancha, data, horario) values ('miss-bardot', d1, 'manha') returning id into b;
  insert into anotacoes (bloqueio_id, origem, cliente, telefone, pessoas, valor, sinal, cliente_conta) values (b, 'buzios', 'Test Resale EN', '+44 7700 900001', 8, 4300, 2150, u2);
  insert into pedidos (cliente, lancha, data, horario, pessoas, status, bloqueio_id, sinal_valor, preco_base) values (u2, 'miss-bardot', d1, 'manha', 8, 'aprovado', b, 2150, 4300) returning id into p;
  cid := virar_credito_revenda(b, (current_date + 365), null);
  out := out || format(E'B1 chat EN: %s\n', (select left(texto, 70) from mensagens m join conversas c on c.id=m.conversa where c.cliente=u2 order by m.id desc limit 1));
  insert into bloqueios (lancha, data, horario) values ('miss-bardot', d1, 'dia') returning id into nb;
  insert into anotacoes (bloqueio_id, origem, cliente, telefone, pessoas, valor, sinal, cliente_conta) values (nb, 'buzios', 'Comprador Teste', '+55 21 90000-0004', 10, 7000, 3500, u4);
  res := revendas_conferir();
  select * into r from revendas where credito_id = cid;
  out := out || format(E'B2 diária vendida: %s revenda=%s ajuste=%s\n', res, r.status, r.repasse_ajuste);
  out := out || format(E'B3 chat EN: %s\n', (select left(texto, 70) from mensagens m join conversas c on c.id=m.conversa where c.cliente=u2 order by m.id desc limit 1));

  -- ===== C) parceiro (angela) diária, comprador só a tarde (parcial) =====
  insert into bloqueios (lancha, data, horario) values ('angela', d1, 'dia') returning id into b;
  insert into anotacoes (bloqueio_id, origem, cliente, telefone, pessoas, valor, sinal, cliente_conta) values (b, 'buzios', 'Prueba Reventa ES', '+54 9 11 0000-0001', 6, 3000, 1500, u3);
  cid := virar_credito_revenda(b, (current_date + 365), null);
  out := out || format(E'C1 chat ES: %s\n', (select left(texto, 70) from mensagens m join conversas c on c.id=m.conversa where c.cliente=u3 order by m.id desc limit 1));
  insert into bloqueios (lancha, data, horario) values ('angela', d1, 'tarde') returning id into nb;
  insert into anotacoes (bloqueio_id, origem, cliente, telefone, pessoas, valor, sinal) values (nb, 'buzios', 'Comprador Teste', '+55 21 90000-0004', 6, 1800, 900);
  res := revendas_conferir();
  out := out || format(E'C2 só tarde: %s revenda=%s\n', res, (select status from revendas where credito_id=cid));
  -- C3 prazo passou: expirada
  update revendas set ate = now() - interval '1 minute' where credito_id = cid;
  res := revendas_conferir();
  out := out || format(E'C3 prazo: %s revenda=%s credito_aberto=%s\n', res, (select status from revendas where credito_id=cid), (select removido_em is null from creditos where id=cid));

  -- ===== D) menos de 7 dias =====
  insert into bloqueios (lancha, data, horario) values ('jc-pescador-buzios', current_date + 5, 'tarde') returning id into b;
  insert into anotacoes (bloqueio_id, origem, cliente, telefone, pessoas, valor, sinal) values (b, 'buzios', 'Teste', '+55 21 90000-0009', 4, 1000, 500);
  begin cid := virar_credito_revenda(b, (current_date + 365), null); out := out || E'D1 ERRO: aceitou 5 dias\n';
  exception when others then out := out || format(E'D1 5 dias: %s\n', sqlerrm); end;

  -- ===== E) cliente usou o crédito antes de vender =====
  insert into bloqueios (lancha, data, horario) values ('jc-pescador-buzios', d1, 'tarde') returning id into b;
  insert into anotacoes (bloqueio_id, origem, cliente, telefone, pessoas, valor, sinal) values (b, 'buzios', 'Teste', '+55 21 90000-0009', 4, 1000, 500);
  cid := virar_credito_revenda(b, (current_date + 365), null);
  update creditos set usado_em = now() where id = cid;
  res := revendas_conferir();
  out := out || format(E'E1 usou crédito: %s revenda=%s\n', res, (select status from revendas where credito_id=cid));

  -- ===== F) antigo status "Em revenda": pedido aprovado não trava o pagamento do novo =====
  insert into bloqueios (lancha, data, horario, revenda, status_manual) values ('jc-pescador-buzios', d1 + 1, 'manha', now(), 'revenda') returning id into b;
  insert into anotacoes (bloqueio_id, origem, cliente, telefone, pessoas, valor, sinal) values (b, 'buzios', 'Teste', '+55 21 90000-0009', 4, 1000, 500);
  insert into pedidos (cliente, lancha, data, horario, pessoas, status, bloqueio_id, sinal_valor, preco_base) values (u1, 'jc-pescador-buzios', d1 + 1, 'manha', 4, 'aprovado', b, 500, 1000);
  insert into pedidos (cliente, lancha, data, horario, pessoas, status, sinal_valor, preco_base) values (u4, 'jc-pescador-buzios', d1 + 1, 'manha', 4, 'pendente', 500, 1000) returning id into np;
  out := out || format(E'F1 pp_vaga novo cliente: %s / confirmar_pago: %s\n', pp_vaga(np, false), confirmar_pago(np));

  raise exception 'RESULTADO%', E'\n' || out;
end $t$;
