-- publicar: auto
-- Barman por DRINK (Rodrigo 21/12): no lugar de escolher item por item, o cliente contrata drinks (Moscow Mule, Caipirinha...).
-- * Cada unidade do drink tem um preço só, o que vem nela (contém) e quantos drinks rende, mais ou menos. Pode ter sabores (limão, kiwi...).
-- * Dá para contratar vários drinks no mesmo passeio. Limite: barmans.drinks_pessoa (padrão 8) drinks estimados por pessoa; 2 unidades sempre passam.
-- * barman_kits = o drink. barman_bebidas = uma linha por sabor (ou uma só), mantida pelo banco: o pedido continua {id, qtd}, sem mudar pagamento e repasse.
-- * Até 12 drinks por empresa. Empresa nova já recebe sugestões desligadas e sem preço; ela ou o administrador edita, põe o valor e liga.
-- Só na diária completa, como os kits. Idempotente.
alter table public.barman_kits add column if not exists neto numeric check (neto is null or (neto >= 1 and neto <= 5000));
alter table public.barman_kits add column if not exists rende int not null default 15 check (rende between 1 and 100);
alter table public.barman_kits add column if not exists sabores text[] not null default '{}';
alter table public.barman_bebidas add column if not exists sabor text;
alter table public.barmans add column if not exists drinks_pessoa int not null default 8 check (drinks_pessoa between 2 and 30);

-- as linhas vendidas de um drink: uma por sabor; sem preço, nenhuma (e o drink desliga)
create or replace function public._barman_drink_sync(p_kit bigint)
returns void language plpgsql security definer set search_path to 'public' as $$
declare k public.barman_kits; s text; n int := 0; v bigint;
begin
  select * into k from public.barman_kits where id = p_kit for update;
  if k.id is null then return; end if;
  update public.barman_bebidas set ativo = false
   where kit = p_kit and ativo and (not k.ativo or k.neto is null or coalesce(sabor, '') <> all (case when cardinality(k.sabores) = 0 then array[''] else k.sabores end));
  if not k.ativo or k.neto is null then update public.barman_kits set no_site = false where id = p_kit; return; end if;
  foreach s in array case when cardinality(k.sabores) = 0 then array[''] else k.sabores end loop
    n := n + 1;
    select id into v from public.barman_bebidas where kit = p_kit and coalesce(sabor, '') = s order by ativo desc, id limit 1;
    if v is null then
      insert into public.barman_bebidas (barman, kit, nome, sabor, neto, ordem) values (k.barman, p_kit, k.nome || case when s <> '' then ' (' || s || ')' else '' end, nullif(s, ''), k.neto, n);
    else
      update public.barman_bebidas set nome = k.nome || case when s <> '' then ' (' || s || ')' else '' end, neto = k.neto, ordem = n, ativo = true where id = v;
    end if;
  end loop;
end $$;
revoke all on function public._barman_drink_sync(bigint) from public, anon, authenticated;

create or replace function public.barman_drink_salvar(p_id bigint, p jsonb, p_barman uuid default null)
returns bigint language plpgsql security definer set search_path to 'public' as $$
declare b uuid := coalesce(p_barman, public._barman_meu()); v bigint := p_id; nm text; ct text; nt numeric; rd int; sb text[] := '{}'; x text;
begin
  if b is null or not public.pode_barman(b) then raise exception 'SEM_PERMISSAO'; end if;
  perform 1 from public.barmans where id = b for update; -- um de cada vez: o limite de drinks vale
  if p_id is not null and not exists (select 1 from public.barman_kits where id = p_id and barman = b and ativo) then raise exception 'NAO_E_SEU'; end if;
  nm := btrim(coalesce(p->>'nome', '')); ct := nullif(left(btrim(coalesce(p->>'contem', '')), 200), '');
  if char_length(nm) not between 2 and 38 then raise exception 'NOME'; end if;
  if coalesce(p->>'neto', '') !~ '^(\d{1,4}(\.\d{1,2})?)?$' then raise exception 'PRECO'; end if;
  nt := nullif(p->>'neto', '')::numeric;
  if nt is not null and (nt < 1 or nt > 5000) then raise exception 'PRECO'; end if;
  if coalesce(p->>'rende', '') !~ '^\d{1,3}$' then raise exception 'RENDE'; end if;
  rd := (p->>'rende')::int;
  if rd < 1 or rd > 100 then raise exception 'RENDE'; end if;
  if jsonb_typeof(coalesce(p->'sabores', '[]'::jsonb)) <> 'array' or jsonb_array_length(coalesce(p->'sabores', '[]'::jsonb)) > 10 then raise exception 'SABORES'; end if;
  for x in select btrim(e) from jsonb_array_elements_text(coalesce(p->'sabores', '[]'::jsonb)) e loop
    if x = '' or lower(x) in (select lower(y) from unnest(sb) y) then continue; end if;
    if char_length(x) > 18 then raise exception 'SABORES'; end if;
    sb := sb || x;
  end loop;
  if p_id is null then
    if (select count(*) from public.barman_kits where barman = b and ativo) >= 12 then raise exception 'DRINKS_DEMAIS'; end if;
    insert into public.barman_kits (barman, nome, incluso, neto, rende, sabores, ordem)
    values (b, nm, ct, nt, rd, sb, (select coalesce(max(ordem), 0) + 10 from public.barman_kits where barman = b)) returning id into v;
  else
    update public.barman_kits set nome = nm, incluso = ct, neto = nt, rende = rd, sabores = sb where id = p_id;
  end if;
  perform public._barman_drink_sync(v);
  return v;
end $$;
revoke all on function public.barman_drink_salvar(bigint, jsonb, uuid) from public, anon;
grant execute on function public.barman_drink_salvar(bigint, jsonb, uuid) to authenticated;

create or replace function public.barman_drink_tirar(p_id bigint)
returns boolean language plpgsql security definer set search_path to 'public' as $$
declare b uuid;
begin
  select barman into b from public.barman_kits where id = p_id and ativo;
  if b is null or not public.pode_barman(b) then raise exception 'SEM_PERMISSAO'; end if;
  update public.barman_kits set ativo = false where id = p_id;
  perform public._barman_drink_sync(p_id);
  return true;
end $$;
revoke all on function public.barman_drink_tirar(bigint) from public, anon;
grant execute on function public.barman_drink_tirar(bigint) to authenticated;
-- as telas de item por item saem
drop function if exists public.barman_kit_salvar(bigint, text, text, boolean, uuid);
drop function if exists public.barman_kit_item_salvar(bigint, bigint, text, text, numeric, int, boolean);

create or replace function public.barman_kits_meus(p_barman uuid default null)
returns jsonb language sql stable security definer set search_path to 'public' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', k.id, 'nome', k.nome, 'contem', k.incluso, 'neto', k.neto, 'rende', k.rende, 'sabores', to_jsonb(k.sabores), 'no_site', k.no_site)
                            order by k.ordem, k.id), '[]'::jsonb)
    from public.barman_kits k
   where k.barman = coalesce(p_barman, public._barman_meu()) and public.pode_barman(k.barman) and k.ativo
$$;
revoke all on function public.barman_kits_meus(uuid) from public, anon;
grant execute on function public.barman_kits_meus(uuid) to authenticated;

-- sugestões para empresa nova (Rodrigo 21/12): desligadas e sem preço; nada de morango (nem sempre acha)
create or replace function public._barman_cardapio_inicial(b uuid)
returns void language plpgsql security definer set search_path to 'public' as $$
begin
  if exists (select 1 from public.barman_kits where barman = b) then return; end if;
  insert into public.barman_kits (barman, nome, incluso, rende, sabores, ordem) values
    (b, 'Moscow Mule', '1 garrafa de vodka (1 L), espuma de gengibre, limão, açúcar e gelo', 18, '{}', 10),
    (b, 'Caipirinha', '1 garrafa de cachaça (1 L), a fruta do sabor escolhido, açúcar e gelo', 16, array['Limão', 'Kiwi', 'Abacaxi', 'Maracujá'], 20),
    (b, 'Caipivodka', '1 garrafa de vodka (1 L), a fruta do sabor escolhido, açúcar e gelo', 16, array['Limão', 'Kiwi', 'Abacaxi', 'Maracujá'], 30),
    (b, 'Gin Tônica', '1 garrafa de gin (750 ml), água tônica, limão, especiarias e gelo', 14, '{}', 40),
    (b, 'Aperol Spritz', '1 garrafa de Aperol (750 ml), espumante, água com gás, laranja e gelo', 10, '{}', 50);
end $$;
revoke all on function public._barman_cardapio_inicial(uuid) from public, anon, authenticated;

do $do$
declare r record; d text;
begin
  for r in select * from (values
    ('public.barmans_site(date,text)', '''padrao'', i.padrao,', '''sabor'', i.sabor, ''rende'', k.rende, ''lim'', b.drinks_pessoa,'),
    -- o pedido guarda o que vem em cada unidade e quanto rende
    ('public.tg_pedido_barman()', '(select k.nome from public.barman_kits k where k.id = bb.kit),', '(select k.nome from public.barman_kits k where k.id = bb.kit), ''sabor'', bb.sabor, ''contem'', (select k.incluso from public.barman_kits k where k.id = bb.kit), ''rende'', (select k.rende from public.barman_kits k where k.id = bb.kit),'),
    ('public.tg_pedido_barman()', 'new.barman_itens := itens; new.barman_pct := b.comissao_pct;', 'if not adm and (select coalesce(sum((z->>''qtd'')::int), 0) > 2 and coalesce(sum((z->>''qtd'')::int * (z->>''rende'')::int), 0) > greatest(coalesce(new.pessoas, 1), 1) * b.drinks_pessoa
                    from jsonb_array_elements(itens) z) then raise exception ''BARMAN_LIMITE''; end if; -- drinks demais para o grupo
  new.barman_itens := itens; new.barman_pct := b.comissao_pct;'),
    ('public.barman_pedido(bigint,uuid,jsonb)', 'when sqlerrm like ''BARMAN_ITENS%'' then ''itens''', 'when sqlerrm like ''BARMAN_ITENS%'' or sqlerrm like ''BARMAN_LIMITE%'' then ''itens'''),
    ('public.barman_salvar(jsonb)', 'if adm and p ? ''oculto'' then', 'if adm and p ? ''drinks_pessoa'' then
    n := nullif(p->>''drinks_pessoa'', '''')::int;
    if n is null or n < 2 or n > 30 then raise exception ''LIMITE_DRINKS''; end if;
    v.drinks_pessoa := n;
  end if;
  if adm and p ? ''oculto'' then'),
    ('public.barman_salvar(jsonb)', 'comissao_pct = v.comissao_pct, oculto', 'comissao_pct = v.comissao_pct, drinks_pessoa = v.drinks_pessoa, oculto')
  ) t(fn, de, para) loop
    d := pg_get_functiondef(r.fn::regprocedure);
    if position(r.para in d) > 0 then continue; end if;
    if position(r.de in d) = 0 then raise exception 'barman drinks: trecho não achado em %: %', r.fn, left(r.de, 60); end if;
    execute replace(d, r.de, r.para);
  end loop;
end $do$;
revoke all on function public.tg_pedido_barman() from public, anon, authenticated;
revoke all on function public.barman_pedido(bigint, uuid, jsonb) from public, anon, authenticated;
grant execute on function public.barman_pedido(bigint, uuid, jsonb) to service_role;
notify pgrst, 'reload schema';
