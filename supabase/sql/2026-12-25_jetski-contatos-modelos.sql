-- publicar: auto
-- Rodrigo 25/12: cliente recebe o WhatsApp da Búzios Jet Ski e a empresa recebe o do cliente e o do marinheiro.
-- Libera a criação dos modelos novos (jet_contato_cliente, jet_contatos_empresa) na próxima rodada do notificar
-- (a criação fica limitada a 1 vez a cada 24 h).
update public.resgate_config set foto_modelo_em = null where id = 1;
