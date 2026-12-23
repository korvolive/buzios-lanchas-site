-- publicar: auto
-- Rodrigo 23/12: comissão do jet ski passa a 20% fixo (antes 15%). Lucas não negocia jet ski.
-- Cliente = líquido do dono + 20% arredondado a R$ 10. Vale para as 4 opções (instrutor/sozinho, 30/60).
create or replace function public.jetski_valor(neto numeric)
returns numeric language sql immutable set search_path to 'public' as $$
  select case when neto is null or neto <= 0 then null else neto + round(neto * 0.20 / 10) * 10 end
$$;
