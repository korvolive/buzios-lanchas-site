-- publicar: auto
-- Lista de passageiros (Rodrigo 30/12/2026): o dono da lancha parceira também recebe o PDF (modelo novo passageiros_pdf_dono).
-- Libera a criação do modelo novo na próxima rodada, sem esperar as 6 h.
update public.passageiros_config set modelo_em = null where id = 1;
