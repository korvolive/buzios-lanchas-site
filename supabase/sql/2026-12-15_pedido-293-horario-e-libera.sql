-- Rodrigo 2026-12-15 (thread do pedido do vendedor Daniel Simas): pedido 293, Miss Bardot 02/01/2027 tarde, 15 pessoas.
-- Muda para 14:30-18:30, embarque Píer Porto da Barra, e libera o pagamento igual ao "Liberar pagamento" do painel
-- (liberar_sinal pede login de administrador; aqui é o mesmo passo a passo): pré-reserva + sinal de 50% do valor do cliente
-- (R$ 4.725 -> R$ 2.362,50). O dono-aprovacao (linkReservaAuto) manda o link no WhatsApp do cliente em ~1 minuto.
-- Só roda se o pedido ainda está pendente e sem sinal liberado. Aplicado pelo workflow (dispatch).
do $$
declare p public.pedidos%rowtype; v numeric; cid bigint; tx text;
begin
  select * into p from public.pedidos where id = 293 for update;
  if p.id is null or p.status <> 'pendente' or p.sinal_liberado_em is not null then
    raise notice 'pedido 293 já liberado ou não pendente: nada a fazer'; return;
  end if;
  perform set_config('buzios.troca', '1', true);
  update public.pedidos set hora_ini = '14:30', hora_fim = '18:30', embarque = 'Píer Porto da Barra', atualizado_em = now() where id = 293;
  perform set_config('buzios.troca', '', true);
  select * into p from public.pedidos where id = 293;
  if p.hora_ini::text not like '14:30%' or p.hora_fim::text not like '18:30%' then
    raise exception 'horário não gravou (%-%)', p.hora_ini, p.hora_fim;
  end if;
  v := round(greatest(coalesce(p.preco_cliente, p.preco_base) - coalesce(p.cupom_valor, 0), 0) / 2, 2);
  if not (v > 0) then raise exception 'sem valor'; end if;
  if p.bloqueio_id is null then perform public._pre_reserva_do_pedido(293); end if;
  update public.pedidos set sinal_valor = v, sinal_liberado_em = now(), atualizado_em = now() where id = 293;
  insert into public.conversas(tipo, cliente) values ('suporte', p.cliente) on conflict (cliente) where tipo = 'suporte' do nothing;
  select id into cid from public.conversas where tipo = 'suporte' and cliente = p.cliente;
  tx := format('Boa notícia: a lancha está disponível! Para confirmar a sua reserva, pague o sinal de R$ %s no botão "Pagar o sinal" (Pix ou cartão). Assim que o pagamento cair, a reserva se confirma automaticamente.',
               translate(to_char(v, 'FM999,999,990.00'), ',.', '.,'));
  insert into public.mensagens(conversa, autor, texto, sistema, pedido) values (cid, null, tx, 'sinal:' || v::text, 293);
  update public.mensagens set texto = split_part(texto, ' Agora vamos conferir', 1) where pedido = 293 and sistema like 'pedido:%';
  update public.conversas set ultima_em = now(), ultima_msg = left(tx, 80), anexo_liberado = true, encerrada_em = null where id = cid;
end $$;
