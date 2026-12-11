-- publicar: auto
-- WhatsApp do vendedor KASSIO132 (Uai Beach) confirmado pelo Rodrigo, que conversa com ele nesse número e cuja chave Pix é o mesmo
-- número (decisão no app, 2026-12-11 19:23 BRT). A conta é de 16/11, antes da tela de código logo após o cadastro, e ele nunca pediu
-- o código, o que travava a comissão em "Falta confirmar WhatsApp". Já aplicado no banco; aqui fica o registro. Só marca se o número ainda é o mesmo.
update public.clientes set whatsapp_ok_em = now()
 where user_id = 'fc92d95a-6ba8-4e56-99d7-2e37ab3c99f6' and whatsapp = '+55 22998648698' and whatsapp_ok_em is null;
