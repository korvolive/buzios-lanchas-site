-- publicar: auto
-- Rodrigo 27/12/2026: "Reservar online" aberto para todos, com proteção contra reserva falsa (sacanear concorrente).
-- O cliente só cria pedido pelo site com o WhatsApp da conta confirmado por código (clientes.whatsapp_ok_em),
-- e no máximo 6 pedidos em 24 h por conta (além do limite antigo de 5 pendentes ao mesmo tempo).
-- O pedido não bloqueia a data: só a pré-reserva curta (depois da aprovação) e o sinal pago. Painel, Lucas e RPCs não passam por esta regra.
-- Idempotente.
drop policy if exists "pedidos: cliente pede" on public.pedidos;
create policy "pedidos: cliente pede" on public.pedidos for insert to authenticated
with check (
  cliente = auth.uid()
  and status = 'pendente'
  and bloqueio_id is null
  and data >= current_date
  and (select count(*) from public.pedidos p where p.cliente = auth.uid() and p.status = 'pendente') < 5
  and exists (select 1 from public.clientes c where c.user_id = auth.uid() and c.whatsapp_ok_em is not null)
  and (select count(*) from public.pedidos p where p.cliente = auth.uid() and p.criado_em > now() - interval '24 hours') < 6
);
