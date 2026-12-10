-- publicar: auto
-- 2026-12-10 (Rodrigo 13:11Z): prazo curto do relançamento depois da pré-reserva vencida passa de 2 horas para 1 hora
-- quando o passeio é em 2 dias ou mais. Mesmo dia (40 min) e véspera (1 h) não mudam.
-- As regras de horário continuam as mesmas, porque o fim é calculado por _prazo_pre_fim: nunca vence entre 23h e 9h
-- (pedido às 22h => 9h do dia seguinte) e o pagamento fecha 40 min antes do passeio.
-- Idempotente: troca só o trecho do 2 h na definição atual de cada função (rodar de novo não faz nada). Mantém grants.
-- Desfazer: trocar de volta "else interval '1 hour' end" por "when dias = 1 then interval '1 hour' else interval '2 hours' end"
--           em _aplicar_prazo_curto e "else '1 hora' end" por "else '2 horas' end" em vencer_pre_pedidos.
do $$
declare d text; n text;
begin
  -- 1) relançamento: _aplicar_prazo_curto
  d := pg_get_functiondef('public._aplicar_prazo_curto(bigint,integer)'::regprocedure);
  n := replace(d, $q$when dias = 1 then interval '1 hour' else interval '2 hours' end$q$, $q$else interval '1 hour' end$q$);
  if n <> d then execute n; end if;
  if pg_get_functiondef('public._aplicar_prazo_curto(bigint,integer)'::regprocedure) ~ $q$interval '2 hours'$q$ then
    raise exception 'prazo curto 1h: _aplicar_prazo_curto ainda tem 2 hours';
  end if;

  -- 2) mensagem do app quando o pedido vence: vencer_pre_pedidos ("novo prazo curto, de 2 horas")
  d := pg_get_functiondef('public.vencer_pre_pedidos()'::regprocedure);
  n := replace(d, $q$else '2 horas' end$q$, $q$else '1 hora' end$q$);
  if n <> d then execute n; end if;
  if pg_get_functiondef('public.vencer_pre_pedidos()'::regprocedure) ~ '2 horas' then
    raise exception 'prazo curto 1h: vencer_pre_pedidos ainda tem 2 horas';
  end if;
end $$;
