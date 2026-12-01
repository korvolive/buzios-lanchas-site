-- publicar: auto
-- Avisos ao marinheiro (Rodrigo 2026-12-01: o fixo da Midas não sabia o horário do passeio; marinheiro informado mais vezes).
-- A função notificar (rodada "fim", a cada 15 min) avisa no app e por e-mail quem pilota o passeio e o marinheiro fixo da lancha:
--   conf = passeio confirmado (e de novo, como "alterado", quando muda data, horário ou embarque: assinatura guarda o que foi avisado)
--   vespera = véspera a partir das 18h; inicio = ~2 h antes do início.
-- Só o servidor lê e grava: RLS ligada e sem política. Idempotente.
create table if not exists public.mar_avisos (
  bloqueio_id bigint not null references public.bloqueios(id) on delete cascade,
  user_id uuid not null,
  tipo text not null,
  assinatura text,
  em timestamptz not null default now(),
  primary key (bloqueio_id, user_id, tipo)
);
alter table public.mar_avisos enable row level security;
revoke all on public.mar_avisos from anon, authenticated;

-- passeios confirmados que já existiam: conta como avisado (sem rajada de e-mails no primeiro dia).
-- Eles continuam recebendo o lembrete da véspera e o de 2 h antes.
insert into public.mar_avisos (bloqueio_id, user_id, tipo, assinatura)
select b.id, u.uid, 'conf', b.data::text || '|' || b.horario || '|' || coalesce(a.hora_ini::text,'') || '|' || coalesce(a.hora_fim::text,'') || '|' || coalesce(a.embarque,'')
from public.bloqueios b
join public.anotacoes a on a.bloqueio_id = b.id
cross join lateral (
  select a.marinheiro as uid where a.marinheiro is not null
  union select m.user_id from public.marinheiros m where m.lancha = b.lancha and m.fixo
) u
where b.data >= (now() at time zone 'America/Sao_Paulo')::date and u.uid is not null
on conflict do nothing;
