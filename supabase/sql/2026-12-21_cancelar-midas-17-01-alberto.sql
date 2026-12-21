-- publicar: auto
-- Rodrigo 21/12: cliente do pedido 304 (Midas, 17/01/2027, dia inteiro) desistiu da viagem. O dono devolveu o repasse ao Rodrigo,
-- o pedido já está cancelado e o cartão foi estornado por inteiro no Asaas. Aqui só libera a data no site e no painel.
-- Idempotente: só apaga se o passeio ainda existir e o pedido estiver cancelado.
delete from public.bloqueios b
 where b.id = 567 and b.lancha = 'midas' and b.data = date '2027-01-17'
   and exists (select 1 from public.pedidos p where p.id = 304 and p.status = 'cancelado');
