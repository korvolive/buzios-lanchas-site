-- publicar: auto
-- Rodrigo 2026-12-06: apagar 3 aberturas falsas do funil do link de vendedor, geradas pelo teste automático do site
-- (POUSADA94, LETICIA5 e OSEUCLUBE, 06/12 às 19:23 de Brasília). Idempotente: depois de apagadas, não acha mais nada.
delete from public.vendedor_funil
 where etapa = 'abriu'
   and sid in ('04q6b8rload9mxcero8h', 'n6gsyfrnvtdmxcert98', 'h0m8w13wsvmxcerxn5');
