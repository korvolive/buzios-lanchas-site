-- publicar: auto
-- Rendimento sempre para menos (Rodrigo 21/12): a partir de 10, arredonda para baixo de 5 em 5 (18 vira 15, 14 vira 10).
-- Como a conta ficou menor que o real, o limite padrão por pessoa cai de 8 para 5 (o administrador muda). Depende de 2026-12-22_barman-drinks.sql. Idempotente.
alter table public.barmans alter column drinks_pessoa set default 5;
do $do$
declare d text := pg_get_functiondef('public.barman_drink_salvar(bigint,jsonb,uuid)'::regprocedure);
  de text := 'if rd < 1 or rd > 100 then raise exception ''RENDE''; end if;'; pa text;
begin
  pa := de || chr(10) || '  if rd >= 10 then rd := (rd / 5) * 5; end if; -- sempre para menos';
  if position(pa in d) > 0 then return; end if;
  if position(de in d) = 0 then raise exception 'barman rende: trecho não achado'; end if;
  execute replace(d, de, pa);
end $do$;
create or replace function public._barman_cardapio_inicial(b uuid)
returns void language plpgsql security definer set search_path to 'public' as $$
begin
  if exists (select 1 from public.barman_kits where barman = b) then return; end if;
  insert into public.barman_kits (barman, nome, incluso, rende, sabores, ordem) values
    (b, 'Moscow Mule', '1 garrafa de vodka (1 L), espuma de gengibre, limão, açúcar e gelo', 15, '{}', 10),
    (b, 'Caipirinha', '1 garrafa de cachaça (1 L), a fruta do sabor escolhido, açúcar e gelo', 10, array['Limão', 'Kiwi', 'Abacaxi', 'Maracujá'], 20),
    (b, 'Caipivodka', '1 garrafa de vodka (1 L), a fruta do sabor escolhido, açúcar e gelo', 10, array['Limão', 'Kiwi', 'Abacaxi', 'Maracujá'], 30),
    (b, 'Gin Tônica', '1 garrafa de gin (750 ml), água tônica, limão, especiarias e gelo', 10, '{}', 40),
    (b, 'Aperol Spritz', '1 garrafa de Aperol (750 ml), espumante, água com gás, laranja e gelo', 8, '{}', 50);
end $$;
revoke all on function public._barman_cardapio_inicial(uuid) from public, anon, authenticated;
notify pgrst, 'reload schema';
