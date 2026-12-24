-- publicar: auto
-- Sem kiwi (Patrick, Cocktail & Dreams, via Rodrigo 24/12): frutas da Caipirinha e da Caipivodka = Limão, Maracujá e Morango, nesta ordem (limão primeiro, é o que mais sai).
-- Vale para as sugestões de empresa nova e para os drinks que já existem com sabor. Depende de 2026-12-22_barman-morango.sql. Idempotente.
create or replace function public._barman_cardapio_inicial(b uuid)
returns void language plpgsql security definer set search_path to 'public' as $$
begin
  if exists (select 1 from public.barman_kits where barman = b) then return; end if;
  insert into public.barman_kits (barman, nome, incluso, rende, sabores, marcas, ordem) values
    (b, 'Moscow Mule', '1 garrafa de vodka (1 L), espuma de gengibre pronta, limão, açúcar e gelo', 15, '{}', '[{"nome":"Smirnoff","neto":null},{"nome":"Absolut","neto":null}]', 10),
    (b, 'Caipirinha', '1 garrafa de cachaça (1 L), a fruta do sabor escolhido, açúcar e gelo', 10, array['Limão', 'Maracujá', 'Morango'], '[]', 20),
    (b, 'Caipivodka', '1 garrafa de vodka (1 L), a fruta do sabor escolhido, açúcar e gelo', 10, array['Limão', 'Maracujá', 'Morango'], '[{"nome":"Smirnoff","neto":null},{"nome":"Absolut","neto":null}]', 30),
    (b, 'Gin Tônica', '1 garrafa de gin (750 ml), água tônica, limão, especiarias e gelo', 10, '{}', '[{"nome":"Gordon''s","neto":null},{"nome":"Tanqueray","neto":null}]', 40),
    (b, 'Aperol Spritz', '1 garrafa de Aperol (750 ml), espumante, água com gás, laranja e gelo', 8, '{}', '[]', 50);
end $$;
revoke all on function public._barman_cardapio_inicial(uuid) from public, anon, authenticated;

-- drinks que já existem: tira kiwi, põe Limão, Maracujá, Morango na frente (outros sabores que a empresa criou ficam depois)
do $do$
declare r record;
begin
  for r in update public.barman_kits k
              set sabores = array['Limão', 'Maracujá', 'Morango']
                         || coalesce(array(select s from unnest(k.sabores) with ordinality u(s, o)
                                            where lower(s) not in ('kiwi', 'limão', 'limao', 'maracujá', 'maracuja', 'morango')
                                            order by o), '{}')
            where k.ativo and k.nome in ('Caipirinha', 'Caipivodka') and cardinality(k.sabores) > 0
              and k.sabores[1:3] is distinct from array['Limão', 'Maracujá', 'Morango']
           returning k.id loop
    perform public._barman_drink_sync(r.id);
  end loop;
end $do$;
