-- publicar: auto
-- 31/12/2026 (Rodrigo, ordem direta): Joyce Quintella, Bubbles 31/12 tarde (bloqueio 836, pedido 455),
-- não vai sair. Sinal pago R$ 1.725 (Pix Asaas, 29/12) vira crédito na Bubbles por 1 ano e a tarde é liberada.
-- Sem estorno e sem mexer no repasse do dono (Rodrigo acerta com o dono). Sem aviso à cliente (não chama _credito_chat).
-- Idempotente: cria o crédito só uma vez e só apaga o passeio se o crédito existir.
insert into public.creditos (cliente, nome, telefone, lancha, valor, valido_ate, origem_data, origem_horario, origem_bloqueio, obs, passeio)
select a.cliente_conta, 'Joyce Quintella', a.telefone, b.lancha, 1725, date '2027-12-31', b.data, b.horario, b.id,
       'Passeio 31/12/2026 tarde cancelado pela cliente; sinal R$ 1.725 virou crédito na Bubbles por 1 ano (Rodrigo 31/12). Repasse ao dono a acertar pelo Rodrigo.',
       jsonb_build_object('bloqueio', to_jsonb(b), 'anotacao', to_jsonb(a))
  from public.bloqueios b join public.anotacoes a on a.bloqueio_id = b.id
 where b.id = 836 and b.lancha = 'bubbles' and b.data = date '2026-12-31'
   and not exists (select 1 from public.creditos where origem_bloqueio = 836);

update public.pedidos set motivo = 'credito'
 where bloqueio_id = 836 and status in ('aprovado', 'pendente')
   and exists (select 1 from public.creditos where origem_bloqueio = 836 and removido_em is null);

delete from public.bloqueios
 where id = 836 and lancha = 'bubbles' and data = date '2026-12-31'
   and exists (select 1 from public.creditos where origem_bloqueio = 836 and removido_em is null);
