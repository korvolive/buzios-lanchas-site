-- publicar: auto
-- Conserto 18/12/2026: o SQL 2026-12-18_neto-hora-extra-v2.sql tirou de authenticated/anon a permissão
-- de public._hora_extra_janela_ok, mas o gatilho tg_hora_extra_janela roda como quem salva (painel).
-- Resultado: qualquer salvar de passeio no painel (ex.: trocar ajudante) dava 403
-- "permission denied for function _hora_extra_janela_ok" e o app mostrava "Não foi possível salvar".
-- O gatilho passa a rodar como dono (security definer), igual ao tg_anotacao_neto_hora_extra.
alter function public.tg_hora_extra_janela() security definer;
alter function public.tg_hora_extra_janela() set search_path to 'public';
