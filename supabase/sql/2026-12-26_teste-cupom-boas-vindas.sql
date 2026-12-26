-- TESTE (não publicar): roda o SQL do PR e desfaz tudo no final com raise exception
do $teste$
declare a text; b text; o text;
begin
execute $arq$-- publicar: auto
-- Cupom de boas-vindas para quem pediu o código no site e não terminou o cadastro (caso cliente final 9339, 26/12/2026).
-- O cliente tocou no pop-up "Garanta seu cupom de desconto", recebeu o código de cadastro pelo número de avisos
-- (21) 99501-0203, não digitou o código e disse ao Lucas que "recebeu um cupom". Como a conta não existia, o cupom
-- não tinha nascido e o briefing do Lucas veio vazio ("nenhum cupom vinculado ao seu número").
-- Agora:
--  1) cupom_do_cliente_operador (briefing do Lucas): número sem conta que pediu o código de cadastro no site mostra o
--     cupom de boas-vindas (R$ 100 Miss Bardot / R$ 50 outras), marcado pendente = entra sozinho na pré-reserva.
--  2) quando a conta desse número nasce (cadastro no site, link de pagamento ou lançamento do Lucas), o cupom é criado
--     na hora, antes de o passeio ser ligado à conta, e _melhor_cupom já o aplica no pedido.
-- Mesmas regras do cupom do site: ligado, 1 por WhatsApp, conta nova, código pedido depois de ligado e há até 30 dias.
-- Idempotente.

-- número (só dígitos) pediu código de cadastro no site e pode ganhar o cupom de boas-vindas?
create or replace function public._cupom_boas_vindas_tel(p_tel text)
returns boolean language plpgsql stable security definer set search_path to 'public' as $f$
declare dig text := right(regexp_replace(coalesce(p_tel, ''), '\D', '', 'g'), 8); cfg public.cupom_site_config;
begin
  if length(dig) < 8 then return false; end if;
  select * into cfg from public.cupom_site_config where id = 1;
  if cfg.id is null or not cfg.ativo then return false; end if;
  if not exists (select 1 from public.wa_cadastro w
                  where right(w.tel_dig, 8) = dig
                    and w.ultimo_envio >= greatest(cfg.desde, now() - interval '30 days')) then
    return false;
  end if;
  -- WhatsApp que já ganhou o cupom de boas-vindas (em qualquer conta) não ganha de novo
  if exists (select 1 from public.cupons q join public.clientes o on o.user_id = q.cliente
              where q.origem = 'boas-vindas' and right(regexp_replace(coalesce(o.whatsapp, ''), '\D', '', 'g'), 8) = dig) then
    return false;
  end if;
  return true;
end $f$;
revoke all on function public._cupom_boas_vindas_tel(text) from public, anon, authenticated;
grant execute on function public._cupom_boas_vindas_tel(text) to service_role;

-- conta nova de um número que pediu o código no site: cria o cupom na hora (nunca trava o cadastro)
create or replace function public.tg_cupom_boas_vindas_conta()
returns trigger language plpgsql security definer set search_path to 'public' as $f$
declare cfg public.cupom_site_config;
begin
  begin
    if new.user_id is null or new.whatsapp is null then return null; end if;
    if new.criado_em is not null and new.criado_em < now() - interval '2 days' then return null; end if;
    if exists (select 1 from public.cupons where cliente = new.user_id and origem = 'boas-vindas') then return null; end if;
    if not public._cupom_boas_vindas_tel(new.whatsapp) then return null; end if;
    if public.e_equipe(new.user_id) then return null; end if;
    if exists (select 1 from public.pedidos p where p.cliente = new.user_id and p.status = 'aprovado') then return null; end if;
    select * into cfg from public.cupom_site_config where id = 1;
    insert into public.cupons (cliente, valor, valor_outras, expira_em, tipo, lancha, origem)
    values (new.user_id, cfg.valor_mb, cfg.valor_outras,
            ((now() at time zone 'America/Sao_Paulo')::date + make_interval(months => cfg.validade_meses))::date,
            'buzios', null, 'boas-vindas')
    on conflict do nothing;
  exception when others then null;
  end;
  return null;
end $f$;
revoke all on function public.tg_cupom_boas_vindas_conta() from public, anon, authenticated;

drop trigger if exists zz_cupom_boas_vindas on public.clientes;
create trigger zz_cupom_boas_vindas after insert or update of whatsapp on public.clientes
  for each row execute function public.tg_cupom_boas_vindas_conta();

-- briefing do Lucas: também mostra o cupom de boas-vindas de quem ainda não tem conta
create or replace function public.cupom_do_cliente_operador(p_tel text)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare dig text := right(regexp_replace(coalesce(p_tel, ''), '\D', '', 'g'), 8); uid uuid; r jsonb; cfg public.cupom_site_config;
begin
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false)) then raise exception 'sem permissao' using errcode = '42501'; end if;
  if length(dig) < 8 then return null; end if;
  select c.user_id into uid from public.clientes c where right(regexp_replace(coalesce(c.whatsapp, ''), '\D', '', 'g'), 8) = dig order by c.criado_em desc limit 1;
  if uid is null then
    -- sem conta: pediu o código de cadastro no site (pop-up do cupom) e ainda não terminou
    if not public._cupom_boas_vindas_tel(dig) then return null; end if;
    select * into cfg from public.cupom_site_config where id = 1;
    return jsonb_build_array(jsonb_build_object('valor', cfg.valor_mb, 'valor_outras', cfg.valor_outras, 'lancha', null,
      'expira_em', ((now() at time zone 'America/Sao_Paulo')::date + make_interval(months => cfg.validade_meses))::date,
      'origem', 'boas-vindas', 'pendente', true,
      'obs', 'cupom de boas-vindas do site: entra sozinho no link da pré-reserva (desconto do total, resto 50/50)'));
  end if;
  perform public.gerar_cupons(uid);
  select jsonb_agg(jsonb_build_object('valor', k.valor, 'valor_outras', k.valor_outras, 'lancha', k.lancha, 'expira_em', k.expira_em, 'origem', coalesce(k.origem, 'passeio')) order by k.expira_em)
    into r from public.cupons k where k.cliente = uid and k.pedido is null and k.expira_em >= (now() at time zone 'America/Sao_Paulo')::date;
  return r;
end $function$;
$arq$;

insert into public.wa_cadastro (tel_dig, hash, expira_em, tentativas, ultimo_envio, envios_dia, dia) values ('5521900000777','x', now(), 0, now(), 1, current_date);
perform set_config('request.jwt.claims', '{"sub":"8b5681a2-732a-4a0b-93a6-43ea0c7ab4d7","role":"authenticated"}', true);
begin
  o := coalesce(public.cupom_do_cliente_operador('5521900000777')::text, 'null') || ' / semcodigo=' || coalesce(public.cupom_do_cliente_operador('5521900000666')::text, 'null');
exception when others then o := 'ERRO ' || sqlerrm;
end;
perform set_config('request.jwt.claims', '', true);
insert into auth.users (id, instance_id, aud, role, email, created_at, updated_at) values ('00000000-0000-4000-8000-000000000777','00000000-0000-0000-0000-000000000000','authenticated','authenticated','teste777@sem-email.lanchaembuzios.com.br', now(), now());
a := format('antes_conta=%s sem_codigo=%s', public._cupom_boas_vindas_tel('5521900000777'), public._cupom_boas_vindas_tel('5521900000666'));
insert into public.clientes (user_id, nome, whatsapp) values ('00000000-0000-4000-8000-000000000777','Teste Ficticio','+55 21900000777') on conflict (user_id) do update set whatsapp = excluded.whatsapp;
select a || ' | cupom=' || coalesce((select json_agg(json_build_object('valor',valor,'outras',valor_outras,'origem',origem,'expira',expira_em))::text from public.cupons where cliente='00000000-0000-4000-8000-000000000777'),'nenhum')
  || ' | depois_conta=' || public._cupom_boas_vindas_tel('5521900000777') || ' | melhor=' || coalesce(public._melhor_cupom('00000000-0000-4000-8000-000000000777','seafari')::text,'null')
  || ' | briefing=' || o into b;
raise exception 'RESULTADO_TESTE %', b;
end $teste$;
