-- publicar: auto
-- Barman: kit a mais do mesmo drink sai mais barato (Rodrigo + Patrick, 23/12/2026).
-- O 1º kit de um drink paga o valor cheio (garrafa + 150 de preparo). Cada kit a mais do MESMO drink e do MESMO sabor
-- (a marca da garrafa pode ser outra) paga só +50 de preparo, porque as frutas e o resto já dão para mais de um.
-- Drink diferente (ou sabor diferente) = insumos diferentes = valor cheio de novo.
-- No banco: barman_kits.desc_mais = quanto cada kit a mais sai mais barato para a empresa (ex.: 150 - 50 = 100).
-- No pedido, cada item de barman_itens ganha neto_mais / valor_mais (preço do kit a mais) e mais (quantos da linha são "a mais").
-- O 1º kit do grupo (drink + sabor) é sempre o item de menor id; o site e o /pagar/ fazem a mesma conta.
-- Idempotente.

alter table public.barman_kits add column if not exists desc_mais numeric not null default 0;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'barman_kits_desc_mais_ck') then
    alter table public.barman_kits add constraint barman_kits_desc_mais_ck check (desc_mais >= 0 and desc_mais <= 5000);
  end if;
end $$;

-- valor líquido de um kit a mais (nunca abaixo de R$ 1)
create or replace function public._barman_neto_mais(p_neto numeric, p_desc numeric)
returns numeric language sql immutable set search_path to 'public' as $f$
  select case when p_neto is null then null when coalesce(p_desc, 0) <= 0 then p_neto else greatest(p_neto - p_desc, 1) end
$f$;

-- marca em cada item quantos são "a mais": o 1º kit do grupo (drink + sabor) fica no item de menor id
create or replace function public._barman_itens_mais(p jsonb)
returns jsonb language sql immutable set search_path to 'public' as $f$
  select coalesce(jsonb_agg(s.e || jsonb_build_object('mais', greatest((s.e->>'qtd')::int - case when (s.e->>'id')::bigint = s.mn then 1 else 0 end, 0)) order by s.o), '[]'::jsonb)
    from (select t.e, t.o, min((t.e->>'id')::bigint) over (partition by t.e->>'kit', coalesce(t.e->>'sabor', '')) mn
            from jsonb_array_elements(coalesce(p, '[]'::jsonb)) with ordinality t(e, o)) s
$f$;

-- soma do pedido: (qtd - mais) x cheio + mais x valor do kit a mais. Pedido antigo (sem "mais") soma igual a antes
create or replace function public._barman_itens_soma(p jsonb, out n numeric, out v numeric)
language sql immutable set search_path to 'public' as $f$
  select coalesce(sum(((x->>'qtd')::numeric - coalesce((x->>'mais')::numeric, 0)) * (x->>'neto')::numeric
                      + coalesce((x->>'mais')::numeric, 0) * coalesce((x->>'neto_mais')::numeric, (x->>'neto')::numeric)), 0),
         coalesce(sum(((x->>'qtd')::numeric - coalesce((x->>'mais')::numeric, 0)) * (x->>'valor')::numeric
                      + coalesce((x->>'mais')::numeric, 0) * coalesce((x->>'valor_mais')::numeric, (x->>'valor')::numeric)), 0)
    from jsonb_array_elements(coalesce(p, '[]'::jsonb)) x
$f$;

revoke all on function public._barman_neto_mais(numeric, numeric) from public, anon, authenticated;
revoke all on function public._barman_itens_mais(jsonb) from public, anon, authenticated;
revoke all on function public._barman_itens_soma(jsonb) from public, anon, authenticated;
grant execute on function public._barman_neto_mais(numeric, numeric) to service_role;
grant execute on function public._barman_itens_mais(jsonb) to service_role;
grant execute on function public._barman_itens_soma(jsonb) to service_role;

-- salvar drink: novo campo desc_mais (sem o campo, mantém o que estava)
create or replace function public.barman_drink_salvar(p_id bigint, p jsonb, p_barman uuid default null::uuid)
returns bigint language plpgsql security definer set search_path to 'public' as $function$
declare b uuid := coalesce(p_barman, public._barman_meu()); v bigint := p_id; nm text; ct text; nt numeric; rd int; sb text[] := '{}'; x text;
  mc jsonb := '[]'::jsonb; m jsonb; mn text; mv numeric; dm numeric;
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
  -- kit a mais do mesmo drink: quanto sai mais barato (0 = sem desconto)
  if p ? 'desc_mais' then
    if coalesce(p->>'desc_mais', '') !~ '^(\d{1,4}(\.\d{1,2})?)?$' then raise exception 'PRECO'; end if;
    dm := coalesce(nullif(p->>'desc_mais', '')::numeric, 0);
    if dm > 5000 then raise exception 'PRECO'; end if;
  else
    dm := coalesce((select desc_mais from public.barman_kits where id = p_id), 0);
  end if;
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
    insert into public.barman_kits (barman, nome, incluso, neto, rende, sabores, marcas, desc_mais, ordem)
    values (b, nm, ct, nt, rd, sb, mc, dm, (select coalesce(max(ordem), 0) + 10 from public.barman_kits where barman = b)) returning id into v;
  else
    update public.barman_kits set nome = nm, incluso = ct, neto = nt, rende = rd, sabores = sb, marcas = mc, desc_mais = dm where id = p_id;
  end if;
  perform public._barman_drink_sync(v);
  return v;
end $function$;

create or replace function public.barman_kits_meus(p_barman uuid default null::uuid)
returns jsonb language sql stable security definer set search_path to 'public' as $function$
  select coalesce(jsonb_agg(jsonb_build_object('id', k.id, 'nome', k.nome, 'contem', k.incluso, 'neto', k.neto, 'rende', k.rende, 'sabores', to_jsonb(k.sabores),
                                               'marcas', k.marcas, 'no_site', k.no_site, 'desc_mais', k.desc_mais)
                            order by k.ordem, k.id), '[]'::jsonb)
    from public.barman_kits k
   where k.barman = coalesce(p_barman, public._barman_meu()) and public.pode_barman(k.barman) and k.ativo
$function$;

-- site e /pagar/: cada item leva também o valor do kit a mais (valor_mais)
create or replace function public.barmans_site(p_data date default null::date, p_lancha text default null::text)
returns jsonb language sql stable security definer set search_path to 'public' as $function$
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', b.id, 'nome', b.nome, 'foto', b.foto, 'fotos', b.fotos, 'bio', b.bio, 'instagram', b.instagram,
      'valor', public.barman_valor(b.diaria, b.comissao_pct), 'valor4', public.barman_valor(b.diaria_4h, b.comissao_pct),
      'livre', p_data is null or public.barman_livre(b.id, p_data) is not null,
      'itens', coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'nome', i.nome, 'detalhe', i.detalhe, 'valor', public.barman_valor(i.neto, b.comissao_pct),
                                                             'valor_mais', public.barman_valor(public._barman_neto_mais(i.neto, k.desc_mais), b.comissao_pct),
                                                             'sabor', i.sabor, 'marca', i.marca, 'rende', k.rende, 'lim', b.drinks_pessoa, 'kit', k.id, 'kit_nome', k.nome, 'kit_incluso', k.incluso)
                                 order by k.ordem, k.id, i.ordem, i.id)
                           from public.barman_bebidas i join public.barman_kits k on k.id = i.kit and k.barman = b.id and k.ativo and k.no_site
                          where i.barman = b.id and i.ativo), '[]'::jsonb))
    order by public.barman_valor(b.diaria, b.comissao_pct), b.nome), '[]'::jsonb)
  from public.barmans b
  where b.ativo and not b.oculto and b.diaria is not null and b.foto is not null
    and (p_lancha is null or public.barman_lancha_ok(p_lancha))
$function$;

-- trigger do pedido, agenda da empresa e "meus barmans" do cliente: trocas pontuais no texto atual (com conferência)
do $$
declare d text; r text[]; i int;
begin
  -- 1) tg_pedido_barman
  d := pg_get_functiondef('public.tg_pedido_barman()'::regprocedure);
  if position('_barman_itens_soma' in d) = 0 then
    r := array[
      $a$'neto', bb.neto, 'valor', public.barman_valor(bb.neto, b.comissao_pct)));$a$,
      $a$'neto', bb.neto, 'valor', public.barman_valor(bb.neto, b.comissao_pct),
                                                           'neto_mais', public._barman_neto_mais(bb.neto, (select k.desc_mais from public.barman_kits k where k.id = bb.kit)),
                                                           'valor_mais', public.barman_valor(public._barman_neto_mais(bb.neto, (select k.desc_mais from public.barman_kits k where k.id = bb.kit)), b.comissao_pct)));$a$,
      $a$  new.barman_itens := itens; new.barman_pct := b.comissao_pct;
  new.barman_neto :=$a$,
      $a$  itens := public._barman_itens_mais(itens); select s.n, s.v into ni, vi from public._barman_itens_soma(itens) s; -- kit a mais do mesmo drink (23/12)
  new.barman_itens := itens; new.barman_pct := b.comissao_pct;
  new.barman_neto :=$a$,
      $a$select coalesce(sum((x->>'qtd')::numeric * (x->>'neto')::numeric), 0), coalesce(sum((x->>'qtd')::numeric * (x->>'valor')::numeric), 0)
          into ni, vi from jsonb_array_elements(coalesce(new.barman_itens, '[]'::jsonb)) x;$a$,
      $a$select s.n, s.v into ni, vi from public._barman_itens_soma(new.barman_itens) s;$a$];
    for i in 1..array_length(r, 1) by 2 loop
      if position(r[i] in d) = 0 then raise exception 'tg_pedido_barman: trecho % não encontrado', (i + 1) / 2; end if;
      d := replace(d, r[i], r[i + 1]);
    end loop;
    execute d;
  end if;
  -- 2) agenda da empresa: não mostra o valor do cliente
  d := pg_get_functiondef('public.barman_agenda'::regproc);
  if position('valor_mais' in d) = 0 then
    if position($a$jsonb_agg(x - 'valor')$a$ in d) = 0 then raise exception 'barman_agenda: trecho não encontrado'; end if;
    execute replace(d, $a$jsonb_agg(x - 'valor')$a$, $a$jsonb_agg(x - 'valor' - 'valor_mais')$a$);
  end if;
  -- 3) cliente: não mostra o líquido da empresa
  d := pg_get_functiondef('public.meus_barmans'::regproc);
  if position('neto_mais' in d) = 0 then
    if position($a$else x - 'neto' end$a$ in d) = 0 then raise exception 'meus_barmans: trecho não encontrado'; end if;
    execute replace(d, $a$else x - 'neto' end$a$, $a$else x - 'neto' - 'neto_mais' end$a$);
  end if;
end $$;

-- Cocktail & Dreams (Patrick): 1º kit = garrafa + 150; kit a mais do mesmo drink = garrafa + 50
update public.barman_kits set desc_mais = 100
 where barman = '5788a245-5bc2-4aba-a08f-2c9c547c7ab4' and ativo and desc_mais = 0;
