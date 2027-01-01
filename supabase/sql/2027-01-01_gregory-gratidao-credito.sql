-- publicar: auto
-- 01/01/2027 (Rodrigo, cartão "Remarcar sem custo, senão crédito"): Gregory Moshal, Gratidão XX 01/01 tarde
-- (bloqueio 552, pedido 286), família doente; Gratidão XX lotada dia 02 e ele vai embora dia 03.
-- Sinal pago US$ 350 (PayPal, 14/12) = R$ 1.750 vira crédito na Gratidão XX por 1 ano e a tarde é liberada.
-- Sem estorno e sem mexer no repasse do dono (R$ 1.250 já pago em 15/12; Rodrigo acerta com o dono).
-- Sem aviso ao cliente pelo sistema (Rodrigo já falou com ele no WhatsApp; não chama _credito_chat).
-- Idempotente: cria o crédito só uma vez e só apaga o passeio se o crédito existir.
insert into public.creditos (cliente, nome, telefone, lancha, valor, valido_ate, origem_data, origem_horario, origem_bloqueio, obs, passeio)
select a.cliente_conta, 'Gregory Moshal', a.telefone, b.lancha, 1750, date '2028-01-01', b.data, b.horario, b.id,
       'Passeio 01/01/2027 tarde cancelado (família doente); sinal US$ 350 (R$ 1.750, PayPal) virou crédito na Gratidão XX por 1 ano (Rodrigo 01/01). Repasse ao dono a acertar pelo Rodrigo.',
       jsonb_build_object('bloqueio', to_jsonb(b), 'anotacao', to_jsonb(a))
  from public.bloqueios b join public.anotacoes a on a.bloqueio_id = b.id
 where b.id = 552 and b.lancha = 'gratidao-xx' and b.data = date '2027-01-01'
   and not exists (select 1 from public.creditos where origem_bloqueio = 552);

update public.pedidos set motivo = 'credito'
 where bloqueio_id = 552 and status in ('aprovado', 'pendente')
   and exists (select 1 from public.creditos where origem_bloqueio = 552 and removido_em is null);

delete from public.bloqueios
 where id = 552 and lancha = 'gratidao-xx' and data = date '2027-01-01'
   and exists (select 1 from public.creditos where origem_bloqueio = 552 and removido_em is null);
