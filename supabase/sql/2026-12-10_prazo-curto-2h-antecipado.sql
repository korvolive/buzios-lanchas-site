-- publicar: auto
-- 2026-12-10 16:52Z (Rodrigo): "quando for antecipado assim, deixa 2 horas mesmo". Reverte a parte de 2+ dias do
-- 2026-12-10_prazo-curto-1h.sql: passeio em 2 dias ou mais volta a 2 horas; véspera 1 h e mesmo dia 40 min continuam.
-- Idempotente: troca só o trecho na definição atual (rodar de novo não faz nada). Mantém grants.
do $$
declare d text; n text;
begin
  d := pg_get_functiondef('public._aplicar_prazo_curto(bigint,integer)'::regprocedure);
  n := replace(d, $q$when dias <= 0 then interval '40 minutes' else interval '1 hour' end$q$,
                  $q$when dias <= 0 then interval '40 minutes' when dias = 1 then interval '1 hour' else interval '2 hours' end$q$);
  if n <> d then execute n; end if;
  if pg_get_functiondef('public._aplicar_prazo_curto(bigint,integer)'::regprocedure) !~ $q$else interval '2 hours' end$q$ then
    raise exception 'prazo curto 2h: _aplicar_prazo_curto sem 2 hours';
  end if;

  d := pg_get_functiondef('public.vencer_pre_pedidos()'::regprocedure);
  n := replace(d, $q$+ 1 then '1 hora' else '1 hora' end$q$, $q$+ 1 then '1 hora' else '2 horas' end$q$);
  if n <> d then execute n; end if;
  if pg_get_functiondef('public.vencer_pre_pedidos()'::regprocedure) !~ '2 horas' then
    raise exception 'prazo curto 2h: vencer_pre_pedidos sem 2 horas';
  end if;
end $$;
