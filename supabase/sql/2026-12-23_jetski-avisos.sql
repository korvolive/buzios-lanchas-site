-- publicar: auto
-- Búzios Jet Ski (Rodrigo 23/12/2026): avisos de WhatsApp para a empresa (reservado, mudou, cancelado, véspera).
-- A edge notificar (jetAvisos) marca aqui cada aviso enviado, uma vez por pedido e tipo.
-- jetski_empresa.whatsapp: número da empresa, usado quando a conta do dono não tem WhatsApp salvo. Idempotente.

alter table public.jetski_empresa add column if not exists whatsapp text;

create table if not exists public.jetski_avisos (
  pedido_id bigint not null,
  tipo text not null check (tipo in ('conf', 'vespera', 'cancel')),
  assinatura text,
  info text,
  data date,
  em timestamptz not null default now(),
  primary key (pedido_id, tipo)
);
create index if not exists jetski_avisos_data on public.jetski_avisos (data);
alter table public.jetski_avisos enable row level security;
revoke all on public.jetski_avisos from public, anon, authenticated;
grant all on public.jetski_avisos to service_role;
