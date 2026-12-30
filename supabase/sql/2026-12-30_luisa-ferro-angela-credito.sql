-- publicar: auto
-- 30/12/2026 (Rodrigo): Luísa Ferro, Ângela 30/12 manhã (bloqueio 426), passeio cancelado.
-- O sinal de R$ 1.050 já virou o crédito 21 (Ângela, válido até 30/12/2027).
-- Aqui só se apaga o passeio, como faz virar_credito. Idempotente: só apaga se o crédito 21 existir
-- e apontar para este passeio.
update public.pedidos set motivo = 'credito'
 where bloqueio_id = 426 and status in ('aprovado', 'pendente')
   and exists (select 1 from public.creditos where id = 21 and origem_bloqueio = 426 and removido_em is null);

delete from public.bloqueios
 where id = 426 and lancha = 'angela' and data = date '2026-12-30'
   and exists (select 1 from public.creditos where id = 21 and origem_bloqueio = 426 and removido_em is null);
