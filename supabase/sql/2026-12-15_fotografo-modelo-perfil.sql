-- publicar: auto
-- O modelo foto_perfil_pendente foi recusado pela Meta (variável no fim do texto). O texto foi corrigido na função notificar;
-- zera a marca para a próxima rodada tentar criar de novo sem esperar 24 h (os que já existem não são recriados).
update public.resgate_config set foto_modelo_em = null where id = 1;
