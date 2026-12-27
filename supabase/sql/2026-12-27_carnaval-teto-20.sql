-- publicar: auto
-- Rodrigo 27/12/2026: o % de Carnaval do dono das parceiras passa a ter teto de 20% (era 25%, igual ao Réveillon).
-- Réveillon continua 25% e a Miss Bardot continua 60% nos dois. Nenhum valor salvo muda (o maior hoje é 20%).
-- Idempotente: troca só a linha do Carnaval de salvar_netos_v3 (a v2 não grava Carnaval).
do $$
declare f record;
  velho text := 'if pc not between 0 and mx or pc7 not between 0 and mx then raise exception ''Carnaval: use de 0%% até %'', mx::text || ''%''; end if;';
  novo text := 'if pc not between 0 and (case when l = ''miss-bardot'' then 60 else 20 end) or pc7 not between 0 and (case when l = ''miss-bardot'' then 60 else 20 end) then raise exception ''Carnaval: use de 0%% até %'', (case when l = ''miss-bardot'' then 60 else 20 end)::text || ''%''; end if;';
begin
  for f in select p.oid from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname = 'salvar_netos_v3' and position(velho in p.prosrc) > 0
  loop
    execute replace(pg_get_functiondef(f.oid), velho, novo);
  end loop;
end $$;
