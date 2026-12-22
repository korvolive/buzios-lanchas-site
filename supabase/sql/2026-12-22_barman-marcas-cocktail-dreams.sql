-- publicar: auto
-- 1) Marcas no drink (Rodrigo 22/12): drink de vodka (Caipivodka, Moscow Mule) dá 2 opções ao cliente, Smirnoff ou Absolut;
--    drink de gin (Gin Tônica) dá Gordon's ou Tanqueray. Só 2 opções por drink.
--    * barman_kits.marcas = até 2 {nome, neto}; neto vazio = o valor do drink (neto do kit). Cada marca pode ter o seu valor.
--    * barman_bebidas.marca: uma linha vendida por sabor x marca (o pedido continua {id, qtd}; pagamento e repasse iguais).
--    * O nome da linha leva sabor e marca: "Caipivodka (Limão, Absolut)" — sai assim no painel, WhatsApp e e-mail.
-- 2) Patrick Oliveira Da Silva (patrickbartender@hotmail.com) vira a empresa Cocktail & Dreams (Rodrigo 22/12, com print do cadastro):
--    WhatsApp dele conferido pelo Rodrigo (marcado como verificado); empresa nasce escondida, como manda o barman_tornar.
-- Depende de 2026-12-22_barman-drinks.sql e 2026-12-22_barman-so-limao-kiwi.sql. Idempotente.
alter table public.barman_kits add column if not exists marcas jsonb not null default '[]'::jsonb;
alter table public.barman_bebidas add column if not exists marca text;

-- as linhas vendidas de um drink: uma por sabor x marca; marca sem valor usa o valor do drink; nada com valor = drink desliga
create or replace function public._barman_drink_sync(p_kit bigint)
returns void language plpgsql security definer set search_path to 'public' as $$
declare k public.barman_kits; s text; m jsonb; mn text; mv numeric; n int := 0; v bigint; ok bigint[] := '{}'; nm text;
begin
  select * into k from public.barman_kits where id = p_kit for update;
  if k.id is null then return; end if;
  if k.ativo then
    foreach s in array case when cardinality(k.sabores) = 0 then array[''] else k.sabores end loop
      for m in select x from jsonb_array_elements(case when jsonb_array_length(k.marcas) = 0 then '[{}]'::jsonb else k.marcas end) x loop
        mn := coalesce(btrim(m->>'nome'), ''); mv := coalesce(nullif(m->>'neto', '')::numeric, k.neto);
        if mv is null then continue; end if;
        n := n + 1;
        nm := k.nome || case when s <> '' or mn <> '' then ' (' || concat_ws(', ', nullif(s, ''), nullif(mn, '')) || ')' else '' end;
        select id into v from public.barman_bebidas where kit = p_kit and coalesce(sabor, '') = s and coalesce(marca, '') = mn order by ativo desc, id limit 1;
        if v is null then
          insert into public.barman_bebidas (barman, kit, nome, sabor, marca, neto, ordem) values (k.barman, p_kit, nm, nullif(s, ''), nullif(mn, ''), mv, n) returning id into v;
        else
          update public.barman_bebidas set nome = nm, neto = mv, ordem = n, ativo = true where id = v;
        end if;
        ok := ok || v;
      end loop;
    end loop;
  end if;
  update public.barman_bebidas set ativo = false where kit = p_kit and ativo and id <> all (ok);
  if cardinality(ok) = 0 then update public.barman_kits set no_site = false where id = p_kit; end if;
end $$;
revoke all on function public._barman_drink_sync(bigint) from public, anon, authenticated;

create or replace function public.barman_drink_salvar(p_id bigint, p jsonb, p_barman uuid default null)
returns bigint language plpgsql security definer set search_path to 'public' as $$
declare b uuid := coalesce(p_barman, public._barman_meu()); v bigint := p_id; nm text; ct text; nt numeric; rd int; sb text[] := '{}'; x text;
  mc jsonb := '[]'::jsonb; m jsonb; mn text; mv numeric;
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
  if rd >= 10 then rd := (rd / 5) * 5; end if; -- sempre para menos
  if jsonb_typeof(coalesce(p->'sabores', '[]'::jsonb)) <> 'array' or jsonb_array_length(coalesce(p->'sabores', '[]'::jsonb)) > 10 then raise exception 'SABORES'; end if;
  for x in select btrim(e) from jsonb_array_elements_text(coalesce(p->'sabores', '[]'::jsonb)) e loop
    if x = '' or lower(x) in (select lower(y) from unnest(sb) y) then continue; end if;
    if char_length(x) > 18 then raise exception 'SABORES'; end if;
    sb := sb || x;
  end loop;
  -- marcas: no máximo 2 (Rodrigo 22/12); cada uma com nome e, se quiser, o seu valor
  if jsonb_typeof(coalesce(p->'marcas', '[]'::jsonb)) <> 'array' or jsonb_array_length(coalesce(p->'marcas', '[]'::jsonb)) > 2 then raise exception 'MARCAS'; end if;
  for m in select e from jsonb_array_elements(coalesce(p->'marcas', '[]'::jsonb)) e loop
    if jsonb_typeof(m) <> 'object' then raise exception 'MARCAS'; end if;
    mn := btrim(coalesce(m->>'nome', ''));
    if coalesce(m->>'neto', '') !~ '^(\d{1,4}(\.\d{1,2})?)?$' then raise exception 'PRECO'; end if;
    mv := nullif(m->>'neto', '')::numeric;
    if mv is not null and (mv < 1 or mv > 5000) then raise exception 'PRECO'; end if;
    if mn = '' then if mv is null then continue; else raise exception 'MARCAS'; end if; end if;
    if char_length(mn) > 24 or exists (select 1 from jsonb_array_elements(mc) y where lower(y->>'nome') = lower(mn)) then raise exception 'MARCAS'; end if;
    mc := mc || jsonb_build_array(jsonb_build_object('nome', mn, 'neto', mv));
  end loop;
  if p_id is null then
    if (select count(*) from public.barman_kits where barman = b and ativo) >= 12 then raise exception 'DRINKS_DEMAIS'; end if;
    insert into public.barman_kits (barman, nome, incluso, neto, rende, sabores, marcas, ordem)
    values (b, nm, ct, nt, rd, sb, mc, (select coalesce(max(ordem), 0) + 10 from public.barman_kits where barman = b)) returning id into v;
  else
    update public.barman_kits set nome = nm, incluso = ct, neto = nt, rende = rd, sabores = sb, marcas = mc where id = p_id;
  end if;
  perform public._barman_drink_sync(v);
  return v;
end $$;
revoke all on function public.barman_drink_salvar(bigint, jsonb, uuid) from public, anon;
grant execute on function public.barman_drink_salvar(bigint, jsonb, uuid) to authenticated;

create or replace function public.barman_kits_meus(p_barman uuid default null)
returns jsonb language sql stable security definer set search_path to 'public' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', k.id, 'nome', k.nome, 'contem', k.incluso, 'neto', k.neto, 'rende', k.rende, 'sabores', to_jsonb(k.sabores),
                                               'marcas', k.marcas, 'no_site', k.no_site)
                            order by k.ordem, k.id), '[]'::jsonb)
    from public.barman_kits k
   where k.barman = coalesce(p_barman, public._barman_meu()) and public.pode_barman(k.barman) and k.ativo
$$;
revoke all on function public.barman_kits_meus(uuid) from public, anon;
grant execute on function public.barman_kits_meus(uuid) to authenticated;

-- sugestões para empresa nova: as 2 marcas já vêm escritas nos drinks de vodka e de gin (valores em branco: a empresa põe)
create or replace function public._barman_cardapio_inicial(b uuid)
returns void language plpgsql security definer set search_path to 'public' as $$
begin
  if exists (select 1 from public.barman_kits where barman = b) then return; end if;
  insert into public.barman_kits (barman, nome, incluso, rende, sabores, marcas, ordem) values
    (b, 'Moscow Mule', '1 garrafa de vodka (1 L), espuma de gengibre pronta, limão, açúcar e gelo', 15, '{}', '[{"nome":"Smirnoff","neto":null},{"nome":"Absolut","neto":null}]', 10),
    (b, 'Caipirinha', '1 garrafa de cachaça (1 L), a fruta do sabor escolhido, açúcar e gelo', 10, array['Limão', 'Kiwi'], '[]', 20),
    (b, 'Caipivodka', '1 garrafa de vodka (1 L), a fruta do sabor escolhido, açúcar e gelo', 10, array['Limão', 'Kiwi'], '[{"nome":"Smirnoff","neto":null},{"nome":"Absolut","neto":null}]', 30),
    (b, 'Gin Tônica', '1 garrafa de gin (750 ml), água tônica, limão, especiarias e gelo', 10, '{}', '[{"nome":"Gordon''s","neto":null},{"nome":"Tanqueray","neto":null}]', 40),
    (b, 'Aperol Spritz', '1 garrafa de Aperol (750 ml), espumante, água com gás, laranja e gelo', 8, '{}', '[]', 50);
end $$;
revoke all on function public._barman_cardapio_inicial(uuid) from public, anon, authenticated;

-- empresa que já tinha as sugestões sem marca (ainda sem valor e desligada): ganha as 2 marcas
update public.barman_kits k set marcas = '[{"nome":"Smirnoff","neto":null},{"nome":"Absolut","neto":null}]'
 where k.ativo and k.marcas = '[]'::jsonb and k.neto is null and k.nome in ('Moscow Mule', 'Caipivodka');
update public.barman_kits k set marcas = '[{"nome":"Gordon''s","neto":null},{"nome":"Tanqueray","neto":null}]'
 where k.ativo and k.marcas = '[]'::jsonb and k.neto is null and k.nome = 'Gin Tônica';

-- site e pedido levam a marca de cada linha
do $do$
declare r record; d text;
begin
  for r in select * from (values
    ('public.barmans_site(date,text)', '''sabor'', i.sabor, ''rende''', '''sabor'', i.sabor, ''marca'', i.marca, ''rende'''),
    ('public.tg_pedido_barman()', '''sabor'', bb.sabor, ''contem''', '''sabor'', bb.sabor, ''marca'', bb.marca, ''contem''')
  ) t(fn, de, para) loop
    d := pg_get_functiondef(r.fn::regprocedure);
    if position(r.para in d) > 0 then continue; end if;
    if position(r.de in d) = 0 then raise exception 'barman marcas: trecho não achado em %: %', r.fn, left(r.de, 60); end if;
    execute replace(d, r.de, r.para);
  end loop;
end $do$;
revoke all on function public.tg_pedido_barman() from public, anon, authenticated;

-- Patrick: WhatsApp conferido + empresa Cocktail & Dreams (escondida até o Rodrigo ligar "No site")
do $do$
declare u uuid; v uuid;
begin
  select id into u from auth.users where lower(email) = 'patrickbartender@hotmail.com';
  if u is null then raise notice 'Patrick: conta não achada'; return; end if;
  update public.clientes set whatsapp_ok_em = now() where user_id = u and whatsapp_ok_em is null and whatsapp = '+55 22999356505';
  select id into v from public.barmans where user_id = u;
  if v is null then
    insert into public.barmans (user_id, nome, whatsapp, diaria, vagas) values (u, 'Cocktail & Dreams', '22999356505', 400, 2) returning id into v;
  else
    update public.barmans set ativo = true, atualizado_em = now() where id = v;
  end if;
  perform public._barman_cardapio_inicial(v);
end $do$;
notify pgrst, 'reload schema';
