-- publicar: auto
-- Rodrigo 2026-12-14 (Vem Verão 28/12, passeio mudado de 14-18 para 10-14 no painel): reserva alterada passa a avisar sozinha,
-- pelo número oficial, o cliente e o dono da lancha (ação alteracao-auto do painel-worker na VPS).
-- wa_em continua sendo "cliente avisado" (o card WhatsApp pendente do painel); wa_dono_em marca o aviso ao dono. Idempotente.
alter table public.alteracoes_pedidas add column if not exists wa_dono_em timestamptz;
