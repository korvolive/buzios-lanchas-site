-- publicar: auto
-- Avisos do barman (Rodrigo 2026-12-16): a edge notificar (rodada "fim") avisa a empresa de barman e o cliente uma vez cada.
-- Igual à foto_avisos: só o servidor lê e grava (RLS ligado, sem políticas).
create table if not exists public.barman_avisos (
  pedido_id bigint not null references public.pedidos(id) on delete cascade,
  quem text not null check (quem in ('f', 'c')),
  tipo text not null check (tipo in ('conf', 'vespera', 'inicio')),
  assinatura text,
  em timestamptz not null default now(),
  primary key (pedido_id, quem, tipo)
);
alter table public.barman_avisos enable row level security;
revoke all on public.barman_avisos from anon, authenticated;
grant all on public.barman_avisos to service_role;
