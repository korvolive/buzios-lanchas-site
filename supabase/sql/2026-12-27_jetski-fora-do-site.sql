-- publicar: auto
-- Rodrigo 27/12/2026: tirar o jet ski do site (páginas das lanchas e "adicionar jet ski" no app do cliente),
-- de forma reversível. O jet ski continua vendido pelo WhatsApp/suporte: nada muda no painel, no Lucas
-- nem nos pedidos já feitos com jet ski. Liga de volta no painel (Jet skis > "Mostrar o jet ski no site").
-- Idempotente: a linha só nasce desligada na primeira vez; depois vale o que o Rodrigo marcar.
create table if not exists public.site_opcoes (
  chave text primary key,
  ligado boolean not null default true,
  atualizado_em timestamptz not null default now()
);
alter table public.site_opcoes enable row level security;
revoke all on table public.site_opcoes from public, anon, authenticated;
grant all on table public.site_opcoes to service_role;
insert into public.site_opcoes (chave, ligado) values ('jetski_no_site', false) on conflict (chave) do nothing;

-- leitura pública de uma opção do site (só true/false; chave desconhecida = ligado)
create or replace function public.site_opcao(p_chave text)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select o.ligado from public.site_opcoes o where o.chave = p_chave), true)
$$;
revoke all on function public.site_opcao(text) from public;
grant execute on function public.site_opcao(text) to anon, authenticated, service_role;

-- só o administrador muda
create or replace function public.site_opcao_definir(p_chave text, p_ligado boolean)
returns boolean language plpgsql security definer set search_path = public as $$
begin
  if not public.e_admin() then raise exception 'SO_ADMIN'; end if;
  if p_chave not in ('jetski_no_site') then raise exception 'CHAVE_INVALIDA'; end if;
  insert into public.site_opcoes (chave, ligado, atualizado_em) values (p_chave, coalesce(p_ligado, false), now())
    on conflict (chave) do update set ligado = excluded.ligado, atualizado_em = now();
  return coalesce(p_ligado, false);
end $$;
revoke all on function public.site_opcao_definir(text, boolean) from public, anon;
grant execute on function public.site_opcao_definir(text, boolean) to authenticated, service_role;
