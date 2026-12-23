-- publicar: auto
-- Búzios Jet Ski (Rodrigo 23/12/2026): o Joel criou a conta; ele passa a ser o dono da empresa.
-- O gatilho jetski_empresa_dono passa todos os jet skis para a conta dele (continuam escondidos até o administrador ligar no site).
-- Idempotente: só grava enquanto a empresa está sem dono.
update public.jetski_empresa
   set dono = '3be50925-45a8-4df1-8a71-de09c4a9e31d', atualizado_em = now()
 where id = 1 and dono is null
   and exists (select 1 from auth.users u where u.id = '3be50925-45a8-4df1-8a71-de09c4a9e31d');
