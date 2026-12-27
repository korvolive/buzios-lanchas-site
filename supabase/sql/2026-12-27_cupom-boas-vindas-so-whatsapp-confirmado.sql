-- publicar: auto
-- Revisão diária 26/12/2026: o cupom de boas-vindas nascia quando o próprio cliente logado trocava o WhatsApp da conta
-- (PATCH em clientes) para qualquer número que tivesse pedido código no site nos últimos 30 dias, sem provar que era dono
-- do número. Assim uma conta nova + um número qualquer davam um cupom, e o dono real do número perdia o dele.
-- Agora: quando a mudança vem do próprio cliente (papel authenticated/anon, sem ser admin), o cupom só nasce com o
-- WhatsApp confirmado por código (clientes.whatsapp_ok_em). Cadastro pelo site (edge cadastro-whatsapp, já grava a
-- confirmação), link de pagamento, Lucas e painel (service_role ou admin) seguem iguais. O gatilho também roda quando
-- a confirmação chega depois (update of whatsapp_ok_em). Idempotente.
create or replace function public.tg_cupom_boas_vindas_conta()
returns trigger language plpgsql security definer set search_path to 'public' as $f$
declare cfg public.cupom_site_config;
begin
  begin
    if new.user_id is null or new.whatsapp is null then return null; end if;
    if new.whatsapp_ok_em is null and coalesce(current_setting('role', true), '') in ('authenticated', 'anon')
       and not coalesce(public.e_admin(), false) then return null; end if;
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
create trigger zz_cupom_boas_vindas after insert or update of whatsapp, whatsapp_ok_em on public.clientes
  for each row execute function public.tg_cupom_boas_vindas_conta();
