-- publicar: auto
-- WhatsApp da Beatriz (MIDVERSA TEAM, empresa de fotografia) confirmado pelo Rodrigo, que conversa com ela nesse número
-- (decisão no app, 2026-12-09 13:41): os códigos da Meta não chegaram no aparelho dela. Só marca se o número ainda é o mesmo.
update public.clientes set whatsapp_ok_em = now()
 where user_id = 'fab8baf2-d574-43f4-ac92-99dbf695c4af' and whatsapp = '+55 21972566655' and whatsapp_ok_em is null;
