-- publicar: auto
-- Revisão diária 22/12/2026: _idioma_tel (função nova da revenda) estava sem search_path fixo (aviso do advisor).
-- ALTER mantém as permissões da função. Idempotente.
alter function public._idioma_tel(text) set search_path = public;
