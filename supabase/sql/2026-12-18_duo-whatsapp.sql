-- publicar: auto
-- Rodrigo 18/12: WhatsApp do Duo Market (22) 99733-1052, que o cliente recebe depois da reserva confirmada. Continua oculto. Idempotente.
update public.mercados set whatsapp = '5522997331052', atualizado_em = now()
 where nome = 'Duo Market' and coalesce(whatsapp, '') <> '5522997331052';
