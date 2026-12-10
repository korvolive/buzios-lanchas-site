-- publicar: auto
-- Kits de pesca: comissão fixa por kit (10% antigas / 15% novas), não o % do passeio.
create or replace function public.pesca_cfg(l text, out ligada boolean, out kits integer, out neto numeric, out valor numeric)
language plpgsql stable security definer set search_path to 'public' as $$
declare d jsonb; pct numeric; tx numeric;
begin
  select dados->'pesca' into d from public.lanchas where slug = l and coalesce(dados->>'tipo', '') <> 'escuna';
  ligada := coalesce((d->>'ligada')::boolean, false);
  kits := case when ligada and coalesce(d->>'kits', '') ~ '^\d+$' then (d->>'kits')::int end;
  neto := case when ligada and coalesce(d->>'neto', '') ~ '^\d+(\.\d+)?$' then (d->>'neto')::numeric end;
  if not ligada or kits is null or kits <= 0 or neto is null or neto < 100 or neto > 200 or l = 'miss-bardot' then
    kits := null; neto := null; valor := null; return;
  end if;
  kits := least(kits, coalesce(public.lancha_capacidade(l), kits));
  -- comissão do kit (Rodrigo 10/12): 10% nas 11 lanchas antigas, 15% nas novas, arredondada a R$10
  -- (sem o mínimo de R$300 do passeio): Seafari 150 -> 170
  pct := case when public.taxa_buzios(l, 1000) <= 100 then 10 else 15 end;
  tx := round(neto * pct / 100 / 10) * 10;
  valor := neto + coalesce(tx, 0);
end $$;
