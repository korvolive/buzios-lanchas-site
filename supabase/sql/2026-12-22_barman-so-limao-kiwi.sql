-- publicar: auto
-- Sabores das sugestões: só limão e kiwi (Rodrigo 21/12, 23h). Vale no lugar de 2026-12-22_barman-sabores-faceis.sql. Idempotente.
create or replace function public._barman_cardapio_inicial(b uuid)
returns void language plpgsql security definer set search_path to 'public' as $$
begin
  if exists (select 1 from public.barman_kits where barman = b) then return; end if;
  insert into public.barman_kits (barman, nome, incluso, rende, sabores, ordem) values
    (b, 'Moscow Mule', '1 garrafa de vodka (1 L), espuma de gengibre pronta, limão, açúcar e gelo', 15, '{}', 10),
    (b, 'Caipirinha', '1 garrafa de cachaça (1 L), a fruta do sabor escolhido, açúcar e gelo', 10, array['Limão', 'Kiwi'], 20),
    (b, 'Caipivodka', '1 garrafa de vodka (1 L), a fruta do sabor escolhido, açúcar e gelo', 10, array['Limão', 'Kiwi'], 30),
    (b, 'Gin Tônica', '1 garrafa de gin (750 ml), água tônica, limão, especiarias e gelo', 10, '{}', 40),
    (b, 'Aperol Spritz', '1 garrafa de Aperol (750 ml), espumante, água com gás, laranja e gelo', 8, '{}', 50);
end $$;
revoke all on function public._barman_cardapio_inicial(uuid) from public, anon, authenticated;
