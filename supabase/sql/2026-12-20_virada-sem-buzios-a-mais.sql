-- publicar: auto
-- Rodrigo 20/12/2026: na virada não tem "Búzios a mais"; a comissão da Búzios é só a % da linha 'virada' (precos_neto).
-- Zera o bz_virada que o SQL 2026-12-20_preco-virada.sql copiou do Réveillon 7h. O painel não mostra mais esse campo.
-- Cliente paga = neto da virada + comissão (precos.virada). Idempotente.
update public.precos set bz_virada = null where bz_virada is not null;
