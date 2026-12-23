-- publicar: auto
-- 23/12/2026 (Rodrigo): a reserva da tarde de 30/12 da Les Zuzu (pedido 383) foi cancelada; o dia 30 volta a ser normal.
-- Tira só a exceção de embarque (BR Marina) desse dia. A tabela e o gatilho ficam para a próxima exceção. Idempotente.
delete from public.embarque_excecao where lancha = 'les-zuzu' and data = '2026-12-30';
