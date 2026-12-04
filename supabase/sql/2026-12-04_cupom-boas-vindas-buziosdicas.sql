-- publicar: auto
-- Página /buziosdicas (2026-12-04, pedido do dono): mesmo cupom de boas-vindas da /petrussia para quem se cadastra pela Búzios Dicas
-- (vendedora Fabrizia, código FABRIZIA360): R$ 100 na Miss Bardot, 1 por pessoa, conta nova, válido 6 meses (gerar_cupom_boas_vindas).
-- Idempotente: só liga se ainda estiver desligado, sem mexer na data de início.
update public.vendedores
   set cupom_boas_vindas = 100, cupom_bv_lancha = 'miss-bardot', cupom_bv_desde = now()
 where codigo = 'FABRIZIA360' and cupom_boas_vindas is null;
