-- publicar: auto
-- Lista de passageiros (Rodrigo 30/12/2026 18:18): "pode disparar o PDF para todos os donos" das listas já preenchidas, avisando das 2 vias.
-- Marca as listas de lanchas parceiras já preenchidas, de passeios de hoje em diante, para a rodada mandar o PDF ao dono
-- (modelo passageiros_pdf_dono_2vias; se a Meta ainda não aprovou, a rodada tenta de novo a cada 15 min, só das 7h às 22h).
update public.passageiros_config set modelo_em = null where id = 1;
update public.listas_passageiros l set pdf_pendente = true
  from public.bloqueios b
 where b.id = l.bloqueio_id and b.lancha <> 'miss-bardot' and b.data >= date '2026-12-30'
   and l.preenchida_em is not null and l.apagada_em is null and jsonb_array_length(coalesce(l.passageiros, '[]'::jsonb)) > 0;
