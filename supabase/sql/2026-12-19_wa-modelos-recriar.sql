-- publicar: auto
-- Rodrigo 19/12: merc_contato_cliente4 foi recusado pela Meta (parâmetro no fim do texto). O novo merc_contato_cliente5
-- é criado na próxima passada do notificar; zera a trava de 24 h para não esperar até amanhã (só cria os que faltam).
update public.resgate_config set foto_modelo_em = null where id = 1;
