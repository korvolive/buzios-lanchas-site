-- publicar: auto
-- 30/12/2026: Gestão Náutica (protótipo) ganha denúncia de clandestino, ocorrência só das regras da cidade
-- (assunto da Marinha é encaminhado à Capitania) e troca de ocupante de cargo. Novos tipos na sala de demonstração. Idempotente.
alter table public.nautica_demo_eventos drop constraint if exists nautica_demo_eventos_tipo_check;
alter table public.nautica_demo_eventos add constraint nautica_demo_eventos_tipo_check check (tipo in
  ('chat','alerta','sos','sos_fim','ajuda','apagar','fixar','suspender','zerar','denuncia','ocorrencia','resolver','cargo'));
