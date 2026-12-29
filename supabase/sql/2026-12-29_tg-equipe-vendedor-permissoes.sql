-- publicar: auto
-- 29/12/2026: o SQL 2026-12-29_marinheiro-por-dono-nao-confirma-whatsapp revogou o EXECUTE de tg_equipe_vendedor
-- (função de gatilho; não roda como RPC). O vigia de permissões alertou. Devolve as permissões como estavam. Idempotente.
grant execute on function public.tg_equipe_vendedor() to anon, authenticated, service_role;
