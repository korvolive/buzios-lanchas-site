-- publicar: auto
-- Sugestões para empresa nova só com fruta fácil de preparar na lancha e que se acha o ano todo (Rodrigo 21/12):
-- sem maracujá, manga, abacaxi (sujeira e trabalho a bordo), morango e tangerina (nem sempre tem). Idempotente.
create or replace function public._barman_cardapio_inicial(b uuid)
returns void language plpgsql security definer set search_path to 'public' as $$
begin
  if exists (select 1 from public.barman_kits where barman = b) then return; end if;
  insert into public.barman_kits (barman, nome, incluso, rende, sabores, ordem) values
    (b, 'Moscow Mule', '1 garrafa de vodka (1 L), espuma de gengibre pronta, limão, açúcar e gelo', 15, '{}', 10),
    (b, 'Caipirinha', '1 garrafa de cachaça (1 L), a fruta do sabor escolhido, açúcar e gelo', 10, array['Limão', 'Kiwi', 'Uva'], 20),
    (b, 'Caipivodka', '1 garrafa de vodka (1 L), a fruta do sabor escolhido, açúcar e gelo', 10, array['Limão', 'Kiwi', 'Uva'], 30),
    (b, 'Gin Tônica', '1 garrafa de gin (750 ml), água tônica, limão, especiarias e gelo', 10, '{}', 40),
    (b, 'Aperol Spritz', '1 garrafa de Aperol (750 ml), espumante, água com gás, laranja e gelo', 8, '{}', 50);
end $$;
revoke all on function public._barman_cardapio_inicial(uuid) from public, anon, authenticated;
