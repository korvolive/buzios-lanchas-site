-- publicar: auto
-- v2: a v1 falhou (bloqueios.id é GENERATED ALWAYS); agora com overriding system value.
-- Rodrigo 28/12/2026: reabrir a pré-reserva do pedido 440 (Miss Bardot, 23/01/2027, dia inteiro),
-- que venceu sem sinal às 22h47 de 27/12, com prazo até 14h (Brasília) de 28/12/2026.
-- Volta o mesmo bloqueio 806 e a mesma anotação (tirados da auditoria), e o mesmo link de pagamento.
-- Prazo: criado_em às 08h de 28/12 -> _prazo_pre_fim = 6 h depois = 14h (mesma regra que todo o sistema lê).
-- Idempotente: só age se o pedido 440 ainda estiver cancelado, sem bloqueio, e a data da Miss Bardot estiver livre.
do $$
begin
  if not exists (select 1 from public.pedidos where id = 440 and status = 'cancelado' and bloqueio_id is null) then
    raise notice 'pedido 440 não está cancelado sem bloqueio: nada a fazer';
    return;
  end if;
  if exists (select 1 from public.bloqueios where id = 806)
     or exists (select 1 from public.bloqueios where lancha = 'miss-bardot' and data = '2027-01-23') then
    raise notice 'data já ocupada ou bloqueio 806 já existe: nada a fazer';
    return;
  end if;
  perform set_config('app.auto_op', '1', true);
  insert into public.bloqueios(id, data, lancha, horario, revenda, criado_em, criado_por, trazido_por, status_manual) overriding system value
  select (a.antes->>'id')::bigint, (a.antes->>'data')::date, a.antes->>'lancha', a.antes->>'horario', null,
         timestamptz '2026-12-28 11:00:00+00', (a.antes->>'criado_por')::uuid, null, null
    from public.auditoria a where a.tabela = 'bloqueios' and a.operacao = 'DELETE' and a.registro = '806'
   order by a.id desc limit 1;
  insert into public.anotacoes overriding system value
  select (jsonb_populate_record(null::public.anotacoes, a.antes)).*
    from public.auditoria a where a.tabela = 'anotacoes' and a.operacao = 'DELETE' and a.registro = '806'
   order by a.id desc limit 1;
  update public.pedidos set status = 'pendente', motivo = null, bloqueio_id = 806,
         pagar_ate = public._prazo_pre_fim(timestamptz '2026-12-28 11:00:00+00', date '2027-01-23'),
         prazo_vencido_em = null, atualizado_em = now()
   where id = 440;
  delete from public.mensagens where pedido = 440 and sistema = 'venceu:0';
end $$;
