-- publicar: auto
-- 2026-12-18 (Rodrigo): a vendedora NICOL BY RIO (NICOL97) quer baixar as fotos das embarcações sem a marca d'água.
-- Os outros vendedores continuam baixando com a marca. A marca é posta no navegador ao baixar (login/index.html, baixarFotoMarca);
-- esta marca por vendedor só diz ao painel para pular a marca d'água. Idempotente.
alter table public.vendedores add column if not exists foto_sem_marca boolean not null default false;

update public.vendedores set foto_sem_marca = true where codigo = 'NICOL97' and not foto_sem_marca;

create or replace function public.foto_sem_marca()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select coalesce((select v.foto_sem_marca from public.vendedores v where v.user_id = auth.uid() and v.ativo), false);
$$;

revoke all on function public.foto_sem_marca() from public, anon;
grant execute on function public.foto_sem_marca() to authenticated, service_role;
