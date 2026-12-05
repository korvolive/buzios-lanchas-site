-- publicar: auto
-- Rodrigo 2026-12-05: avisar o administrador (push no app e e-mail) quando um cliente concluir o cadastro pelo QR code ou link
-- de um parceiro/vendedor (recepção de hotel, restaurante...), com nome do cliente, horário e parceiro, para ver se a parceria rende.
-- Todo cadastro ligado a vendedor passa por public.cliente_vendedor (vincular_vendedor, liga_lead_vendedor, tg_anotacao_lead,
-- pedido_vendedor). O trigger põe o aviso na fila public.avisos_cadastro_vendedor quando o cliente ganha um vendedor novo; a
-- função aviso-cadastro-vendedor manda (pg_net na hora; cron de 15 em 15 min só se sobrou algo). Nada vai ao cliente nem ao
-- vendedor. Troca feita pelo administrador no painel não avisa. Idempotente.

create table if not exists public.avisos_cadastro_vendedor (
  id bigint generated always as identity primary key,
  cliente uuid not null,
  vendedor uuid not null,
  criado_em timestamptz not null default now(),
  enviado_em timestamptz,
  tentativas int not null default 0,
  resultado jsonb
);
create unique index if not exists avisos_cadastro_vendedor_um on public.avisos_cadastro_vendedor (cliente, vendedor);
create index if not exists avisos_cadastro_vendedor_pend on public.avisos_cadastro_vendedor (criado_em) where enviado_em is null;
alter table public.avisos_cadastro_vendedor enable row level security;
drop policy if exists avisos_cadastro_vendedor_admin on public.avisos_cadastro_vendedor;
create policy avisos_cadastro_vendedor_admin on public.avisos_cadastro_vendedor for select using (public.e_admin());
revoke all on public.avisos_cadastro_vendedor from anon, authenticated;
grant select on public.avisos_cadastro_vendedor to authenticated;

create or replace function public.aviso_cadastro_vendedor_chamar() returns void language plpgsql security definer set search_path = public as $$
begin
  perform net.http_post(url := 'https://sqoperylsqcbcjpcrlnp.supabase.co/functions/v1/aviso-cadastro-vendedor',
    headers := jsonb_build_object('content-type','application/json','x-chave',chave),
    body := '{"acao":"enviar"}'::jsonb, timeout_milliseconds := 30000)
  from public.resgate_config where id = 1 and chave is not null;
exception when others then null;
end $$;
revoke all on function public.aviso_cadastro_vendedor_chamar() from public, anon, authenticated;

-- cliente ganhou vendedor novo: um aviso por cliente+vendedor (renovar o mesmo vendedor não repete); nunca atrapalha o cadastro
create or replace function public.tg_aviso_cadastro_vendedor() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.vendedor is null or (tg_op = 'UPDATE' and old.vendedor is not distinct from new.vendedor) then return null; end if;
  if public.e_admin() then return null; end if; -- troca manual no painel
  begin
    insert into public.avisos_cadastro_vendedor (cliente, vendedor) values (new.cliente, new.vendedor) on conflict do nothing;
    if found then perform public.aviso_cadastro_vendedor_chamar(); end if;
  exception when others then null;
  end;
  return null;
end $$;
revoke all on function public.tg_aviso_cadastro_vendedor() from public, anon, authenticated;
drop trigger if exists zz_aviso_cadastro_vendedor on public.cliente_vendedor;
create trigger zz_aviso_cadastro_vendedor after insert or update of vendedor on public.cliente_vendedor
  for each row execute function public.tg_aviso_cadastro_vendedor();

do $$ begin
  perform cron.unschedule('aviso-cadastro-vendedor') where exists (select 1 from cron.job where jobname = 'aviso-cadastro-vendedor');
  perform cron.schedule('aviso-cadastro-vendedor', '*/15 * * * *',
    $c$select public.aviso_cadastro_vendedor_chamar() where exists (select 1 from public.avisos_cadastro_vendedor where enviado_em is null and tentativas < 5 and criado_em > now() - interval '2 days')$c$);
end $$;
