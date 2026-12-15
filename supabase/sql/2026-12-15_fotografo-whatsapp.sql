-- publicar: auto
-- Fotógrafo, fase 2 (Rodrigo 2026-12-15): avisos também pelo WhatsApp oficial (modelos criados pela função notificar).
-- foto_modelo_em: última tentativa de criar os modelos do fotógrafo (1 a cada 24 h).
alter table public.resgate_config add column if not exists foto_modelo_em timestamptz;
-- perfil_aviso_em: quando o fotógrafo recebeu no WhatsApp a lista do que falta no perfil (uma vez).
alter table public.fotografos add column if not exists perfil_aviso_em timestamptz;

-- MIDVERSA TEAM: o WhatsApp do perfil ficou "0272566655" (faltou o 21 9); o número confirmado da conta é +55 21 97256-6655.
-- É o número que o cliente recebe depois do sinal. Só troca se ainda estiver com o valor errado.
update public.fotografos set whatsapp = '21972566655'
 where id = '9a9e141a-7a6f-449b-a9e5-7400d9566d37' and whatsapp = '0272566655';
