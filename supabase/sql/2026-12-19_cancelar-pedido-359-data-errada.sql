-- publicar: auto
-- Rodrigo 19/12 (cartão de decisão "Estornar tudo agora"): cliente digitou 30/11 querendo dezembro/2026 e a Miss Bardot
-- foi lançada para 29/11/2027 (pedido 359). O pedido já está cancelado e o Pix de R$ 1.950 foi mandado estornar no Asaas.
-- Aqui só libera a data no site e no painel. Idempotente: só apaga se o passeio ainda existir e o pedido estiver cancelado.
delete from public.bloqueios b
 where b.id = 631 and b.lancha = 'miss-bardot' and b.data = date '2027-11-29'
   and exists (select 1 from public.pedidos p where p.id = 359 and p.status = 'cancelado');
