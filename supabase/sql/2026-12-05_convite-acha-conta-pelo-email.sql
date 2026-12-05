-- publicar: auto
-- Conta repetida (caso Maria Joy Galles 05/12/2026): o painel lançou a reserva com e-mail, o convite-email criou uma conta
-- "esperando" com esse e-mail e, 2 min depois, o link do WhatsApp (?c=) procurou conta só pelo telefone, não achou e criou
-- outra (wa<tel>@sem-email). Agora _convite_pagar também procura pelo e-mail do convite:
--  - conta de verdade com esse e-mail e com cadastro de cliente: o passeio vai para ela;
--  - conta "esperando" do convite (nunca entrou, e-mail não confirmado, sem cadastro, sem pedido): devolve "reusar" e o
--    cadastro-whatsapp transforma essa conta na conta do WhatsApp, sem criar outra.
-- Equipe e painel nunca entram. Depois apaga as contas "esperando" que já ficaram repetidas (sem nada dentro). Idempotente.

create or replace function public._convite_pagar(p_codigo uuid, p_uid uuid default null::uuid)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public', 'auth'
as $function$
declare cv record; u uuid := p_uid; pd record; tk text; td text; bd date; eu record; em text;
begin
  if coalesce(auth.role(), '') <> 'service_role' and current_user not in ('postgres', 'service_role') then raise exception 'Sem acesso'; end if;
  select id, email, nome, telefone, tel_dig, bloqueio_id, criado_em into cv from public.convites where codigo = p_codigo;
  if cv.id is null or cv.bloqueio_id is null or cv.criado_em < now() - interval '30 days' then return jsonb_build_object('erro', 'link'); end if;
  select data into bd from public.bloqueios where id = cv.bloqueio_id;
  if bd is null or bd < (now() at time zone 'America/Sao_Paulo')::date then return jsonb_build_object('erro', 'link'); end if;
  td := regexp_replace(coalesce(nullif(cv.tel_dig, ''), cv.telefone, ''), '\D', '', 'g');
  em := nullif(lower(btrim(coalesce(cv.email, ''))), '');
  select id, cliente into pd from public.pedidos where bloqueio_id = cv.bloqueio_id order by id desc limit 1;
  if pd.id is not null then u := pd.cliente;
  else
    if u is not null and (public.e_equipe(u) or exists (select 1 from public.papeis_painel pp where pp.user_id = u)) then u := null; end if;
    if u is null and length(td) >= 10 then
      select c.user_id into u from public.clientes c
       where public._dig(c.whatsapp) = td and c.whatsapp_ok_em is not null
         and not public.e_equipe(c.user_id)
         and not exists (select 1 from public.papeis_painel pp where pp.user_id = c.user_id)
       order by c.whatsapp_ok_em desc, c.criado_em desc limit 1;
    end if;
    -- conta com o e-mail do convite (não a sem-email): de verdade -> liga; "esperando" do convite -> reusa
    if u is null and p_uid is null and em is not null and em not like '%@sem-email.lanchaembuzios.com.br' then
      select x.id, x.email_confirmed_at, x.last_sign_in_at,
             exists (select 1 from public.clientes c where c.user_id = x.id) as tem_cli,
             exists (select 1 from public.pedidos p where p.cliente = x.id) as tem_ped
        into eu from auth.users x
       where lower(x.email) = em
         and not public.e_equipe(x.id)
         and not exists (select 1 from public.papeis_painel pp where pp.user_id = x.id)
       limit 1;
      if eu.id is not null then
        if eu.email_confirmed_at is null and eu.last_sign_in_at is null and not eu.tem_cli and not eu.tem_ped then
          return jsonb_build_object('precisa_conta', true, 'nome', coalesce(cv.nome, ''), 'tel', td, 'wa', public._wa_fmt(cv.telefone, td), 'email', coalesce(cv.email, ''), 'reusar', eu.id);
        end if;
        if eu.tem_cli then u := eu.id; end if; -- sem cadastro (clientes) a conta não recebe passeio: segue como antes
      end if;
    end if;
    if u is null then
      return jsonb_build_object('precisa_conta', true, 'nome', coalesce(cv.nome, ''), 'tel', td, 'wa', public._wa_fmt(cv.telefone, td), 'email', coalesce(cv.email, ''));
    end if;
    perform public._ligar_passeio(cv.bloqueio_id, u);
    select id, cliente into pd from public.pedidos where bloqueio_id = cv.bloqueio_id order by id desc limit 1;
  end if;
  update public.convites set resgatado_em = coalesce(resgatado_em, now()) where id = cv.id;
  if pd.id is null then return jsonb_build_object('erro', 'pedido'); end if;
  select id, status, sinal_valor, jetski_valor into pd from public.pedidos where id = pd.id;
  if pd.status = 'pendente' and coalesce(pd.sinal_valor, 0) > 0 then
    insert into public.pagamentos_pp (pedido, moeda, valor, atualizado_em)
    values (pd.id, 'BRL', pd.sinal_valor + coalesce(pd.jetski_valor, 0), now()) on conflict (pedido) do nothing;
  end if;
  select token::text into tk from public.pagamentos_pp where pedido = pd.id;
  if tk is null then return jsonb_build_object('erro', 'pedido', 'pedido', pd.id); end if;
  update public.pedidos set paypal_link = coalesce(paypal_link, 'https://lanchaembuzios.com.br/pagar/?p=' || pd.id || '&k=' || tk) where id = pd.id;
  return jsonb_build_object('link', '/pagar/?p=' || pd.id || '&k=' || tk, 'pedido', pd.id, 'uid', u);
end $function$;

revoke all on function public._convite_pagar(uuid, uuid) from public, anon, authenticated;
grant execute on function public._convite_pagar(uuid, uuid) to service_role;

-- Limpeza: contas "esperando" do convite por e-mail que ficaram repetidas, porque o mesmo cliente já tem a conta do WhatsApp
-- com esse e-mail anotado (4 contas em 05/12). Só apaga se nunca entrou, e-mail não confirmado
-- e não tem nada ligado (cadastro, pedido, passeio, conversa, cupom, crédito, avaliação, Asaas, equipe).
do $$
declare g record;
begin
  for g in
    select x.id from auth.users x
     where x.last_sign_in_at is null and x.email_confirmed_at is null
       and x.email not like '%@sem-email.lanchaembuzios.com.br'
       and exists (select 1 from auth.users w where w.email like '%@sem-email.lanchaembuzios.com.br'
                    and lower(w.raw_user_meta_data->>'email_informado') = lower(x.email))
       and not exists (select 1 from public.clientes where user_id = x.id)
       and not exists (select 1 from public.perfis where user_id = x.id)
       and not exists (select 1 from public.pedidos where cliente = x.id)
       and not exists (select 1 from public.anotacoes where cliente_conta = x.id)
       and not exists (select 1 from public.conversas where cliente = x.id)
       and not exists (select 1 from public.cupons where cliente = x.id)
       and not exists (select 1 from public.creditos where cliente = x.id)
       and not exists (select 1 from public.avaliacoes where cliente = x.id)
       and not exists (select 1 from public.asaas_clientes where user_id = x.id)
       and not exists (select 1 from public.admins where user_id = x.id)
       and not exists (select 1 from public.papeis_painel where user_id = x.id)
       and not public.e_equipe(x.id)
  loop
    delete from public.numeros_conta where user_id = g.id;
    delete from auth.users where id = g.id;
  end loop;
end $$;
