-- publicar: auto
-- Avaliação por lancha (27/12/2026): registra quando o cliente ABRE a página /avaliar-google/?r=&k= (antes só contava
-- quem chegava ao Google, então quem abria e fechava ficava invisível e o lembrete achava que ninguém tinha visto).
-- Só com a chave do passeio; no máximo 1 por minuto e 10 por dia por passeio. Idempotente.
create table if not exists public.avaliacao_aberturas (
  id bigint generated always as identity primary key,
  bloqueio_id bigint not null references public.bloqueios(id) on delete cascade,
  criado_em timestamptz not null default now()
);
alter table public.avaliacao_aberturas enable row level security;
drop policy if exists avaliacao_aberturas_admin on public.avaliacao_aberturas;
create policy avaliacao_aberturas_admin on public.avaliacao_aberturas for select to authenticated using (public.e_admin());
create index if not exists avaliacao_aberturas_b on public.avaliacao_aberturas (bloqueio_id, criado_em);

create or replace function public.avaliacao_abriu(r bigint, k text)
returns void language plpgsql security definer set search_path to 'public' as $$
declare b bigint;
begin
  b := public._avaliacao_passeio_por_chave(r, k);
  if b is null then return; end if;
  if exists (select 1 from public.avaliacao_aberturas where bloqueio_id = b and criado_em > now() - interval '1 minute') then return; end if;
  if (select count(*) from public.avaliacao_aberturas where bloqueio_id = b and criado_em > now() - interval '1 day') >= 10 then return; end if;
  insert into public.avaliacao_aberturas (bloqueio_id) values (b);
end $$;
revoke all on function public.avaliacao_abriu(bigint, text) from public;
grant execute on function public.avaliacao_abriu(bigint, text) to anon, authenticated, service_role;
