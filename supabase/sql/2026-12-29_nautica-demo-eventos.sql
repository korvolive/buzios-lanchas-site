-- publicar: auto
-- 29/12/2026: protótipo da Gestão Náutica (lanchaembuzios.com.br/nautica/) para a Prefeitura de Búzios.
-- "Sala de demonstração" compartilhada entre aparelhos: chat náutico, alerta/SOS e respostas de quem vai ajudar.
-- Só dados de exemplo (nenhum cliente, nenhum pagamento). Ninguém lê ou grava direto: só a edge function nautica-demo
-- (service_role), que valida tudo, limita por IP e apaga o que passou de 3 dias. Idempotente.
create table if not exists public.nautica_demo_eventos (
  id bigint generated always as identity primary key,
  criado timestamptz not null default now(),
  uid text not null unique,
  tipo text not null check (tipo in ('chat','alerta','sos','sos_fim','ajuda','apagar','fixar','suspender','zerar')),
  autor text,
  papel text,
  lancha text,
  texto text,
  lat double precision,
  lon double precision,
  ref text,
  extra jsonb,
  ip_hash text
);
create index if not exists nautica_demo_eventos_criado on public.nautica_demo_eventos (criado);
create index if not exists nautica_demo_eventos_ip on public.nautica_demo_eventos (ip_hash, criado);
alter table public.nautica_demo_eventos enable row level security;
revoke all on public.nautica_demo_eventos from public, anon, authenticated;
grant select, insert, delete on public.nautica_demo_eventos to service_role;
