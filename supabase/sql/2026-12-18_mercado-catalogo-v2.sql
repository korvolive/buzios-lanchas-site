-- publicar: auto
-- Catálogo 2 do mercado (Rodrigo 2026-12-18):
--  * cervejas Corona (long neck, lata 350 ml e Coronita), Heineken e Stella Artois Pure Gold (long neck ou lata 350 ml; latão não);
--  * espumantes Chandon e Bottega (sem Salton); vinhos branco e rosé que o Duo tem na prateleira (fotos do Thiago; líquido = preço de prateleira por enquanto, Rodrigo 18/12);
--  * cada item tem foto (img/mercado/*.svg no site);
--  * o mercado só muda o preço, e dentro de uma faixa (60% a 200% do preço de referência da Búzios Lanchas), contra erro de digitação;
--  * o cliente tem limite de quantidade por tipo, de acordo com o número de pessoas da lancha.
-- Idempotente.

alter table public.mercado_produtos drop constraint if exists mercado_produtos_categoria_check;
alter table public.mercado_produtos add constraint mercado_produtos_categoria_check check (categoria in
  ('cerveja', 'espumante', 'vinho_branco', 'vinho_rose', 'vinho', 'gin', 'vodka', 'whisky', 'destilado', 'sem_alcool', 'carne', 'petisco', 'outro'));
alter table public.mercado_produtos add column if not exists foto text check (foto is null or foto ~ '^img/mercado/[a-z0-9-]{2,60}\.(svg|webp|png|jpg)$');
alter table public.mercado_produtos add column if not exists ref numeric check (ref is null or (ref >= 0.5 and ref <= 5000));

-- faixa de preço que o mercado pode usar (contra erro de digitação): 60% a 200% da referência
create or replace function public.mercado_faixa(ref numeric)
returns numeric[] language sql immutable as $$
  select case when ref is null then array[0.5, 5000]::numeric[] else array[greatest(0.5, round(ref * 0.6, 2)), least(5000, round(ref * 2, 2))] end
$$;
grant execute on function public.mercado_faixa(numeric) to authenticated, service_role;

-- grupo de limite de cada categoria
create or replace function public.mercado_grupo(categoria text)
returns text language sql immutable as $$
  select case
    when categoria = 'cerveja' then 'cerveja'
    when categoria in ('espumante', 'vinho_branco', 'vinho_rose', 'vinho') then 'vinho'
    when categoria in ('gin', 'vodka', 'whisky', 'destilado') then 'destilado'
    when categoria = 'sem_alcool' then 'sem_alcool'
    when categoria = 'carne' then 'carne'
    else 'petisco' end
$$;
grant execute on function public.mercado_grupo(text) to anon, authenticated, service_role;

-- quanto o cliente pode pedir de cada grupo (unidades; garrafas; kg), pelo número de pessoas (casal conta como 2).
-- O site usa a mesma conta (mcLim em index.html e pagar/index.html).
create or replace function public.mercado_limite(grupo text, pessoas int)
returns int language sql immutable as $$
  select case grupo
    when 'cerveja' then least(144, greatest(24, 12 * p))
    when 'vinho' then least(12, greatest(3, p))
    when 'destilado' then least(6, greatest(2, ceil(p / 2.0)::int))
    when 'sem_alcool' then least(72, greatest(12, 6 * p))
    when 'carne' then least(8, greatest(2, ceil(p / 2.0)::int))
    else least(16, greatest(3, p)) end
  from (select greatest(2, coalesce(pessoas, 2)) p) x
$$;
grant execute on function public.mercado_limite(text, int) to anon, authenticated, service_role;

-- o mercado só muda o preço (dentro da faixa); o resto é do administrador. Preço que o administrador põe vira a referência.
create or replace function public.mercado_produto_salvar(p_id bigint, p_categoria text, p_nome text, p_detalhe text, p_neto numeric, p_pacote int,
                                                         p_ativo boolean default true, p_mercado uuid default null)
returns bigint language plpgsql security definer set search_path to 'public' as $$
declare m uuid := coalesce(p_mercado, public._mercado_meu()); v_id bigint; i public.mercado_produtos; f numeric[];
begin
  if m is null or not public.pode_mercado(m) then raise exception 'SEM_PERMISSAO'; end if;
  if p_id is not null then
    select * into i from public.mercado_produtos where id = p_id and mercado = m;
    if i.id is null then raise exception 'NAO_E_SEU'; end if;
  end if;
  if not public.e_admin() then
    if p_id is null or not coalesce(p_ativo, true) then raise exception 'SO_ADMIN'; end if;
    if p_neto is null or p_neto < 0.5 or p_neto > 5000 then raise exception 'PRECO'; end if;
    f := public.mercado_faixa(i.ref);
    if p_neto < f[1] or p_neto > f[2] then raise exception 'PRECO_LIMITE'; end if;
    update public.mercado_produtos set neto = round(p_neto, 2) where id = p_id;
    return p_id;
  end if;
  if p_id is not null and not coalesce(p_ativo, true) then
    update public.mercado_produtos set ativo = false where id = p_id; return p_id;
  end if;
  if length(btrim(coalesce(p_nome, ''))) < 2 then raise exception 'NOME'; end if;
  if p_categoria is null or p_categoria not in ('cerveja', 'espumante', 'vinho_branco', 'vinho_rose', 'vinho', 'gin', 'vodka', 'whisky', 'destilado',
                                               'sem_alcool', 'carne', 'petisco', 'outro') then raise exception 'CATEGORIA'; end if;
  if p_neto is null or p_neto < 0.5 or p_neto > 5000 then raise exception 'PRECO'; end if;
  if p_pacote is null or p_pacote < 1 or p_pacote > 48 then raise exception 'PACOTE'; end if;
  if p_id is null then
    if (select count(*) from public.mercado_produtos where mercado = m and ativo) >= 150 then raise exception 'LIMITE'; end if;
    insert into public.mercado_produtos (mercado, categoria, nome, detalhe, neto, ref, pacote, ordem)
      values (m, p_categoria, left(btrim(p_nome), 60), nullif(left(btrim(coalesce(p_detalhe, '')), 60), ''), round(p_neto, 2), round(p_neto, 2), p_pacote,
              coalesce((select max(ordem) from public.mercado_produtos where mercado = m), 0) + 10)
      returning id into v_id;
    return v_id;
  end if;
  update public.mercado_produtos set categoria = p_categoria, nome = left(btrim(p_nome), 60), detalhe = nullif(left(btrim(coalesce(p_detalhe, '')), 60), ''),
    neto = round(p_neto, 2), ref = round(p_neto, 2), pacote = p_pacote, ativo = true where id = p_id;
  return p_id;
end $$;
revoke all on function public.mercado_produto_salvar(bigint, text, text, text, numeric, int, boolean, uuid) from public, anon;
grant execute on function public.mercado_produto_salvar(bigint, text, text, text, numeric, int, boolean, uuid) to authenticated;

-- painel: catálogo com foto e a faixa de preço permitida
drop function if exists public.mercado_produtos_meus(uuid);
create function public.mercado_produtos_meus(p_mercado uuid default null)
returns table (id bigint, categoria text, nome text, detalhe text, neto numeric, pacote int, valor numeric, ativo boolean, ordem int,
               foto text, preco_min numeric, preco_max numeric)
language sql stable security definer set search_path to 'public' as $$
  select i.id, i.categoria, i.nome, i.detalhe, i.neto, i.pacote, case when public.e_admin() then public.mercado_preco(i.neto, m.comissao_pct) end, i.ativo, i.ordem,
         i.foto, (public.mercado_faixa(i.ref))[1], (public.mercado_faixa(i.ref))[2]
    from public.mercado_produtos i join public.mercados m on m.id = i.mercado
   where i.mercado = coalesce(p_mercado, public._mercado_meu()) and public.pode_mercado(i.mercado)
   order by i.ativo desc, i.ordem, i.nome
$$;
revoke all on function public.mercado_produtos_meus(uuid) from public, anon;
grant execute on function public.mercado_produtos_meus(uuid) to authenticated;

-- site: com foto e grupo de limite de cada item
create or replace function public.mercados_site(p_data date default null)
returns jsonb language sql stable security definer set search_path to 'public' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', m.id, 'nome', m.nome, 'foto', m.foto, 'bio', m.bio, 'instagram', m.instagram,
      'minimo', m.minimo, 'antecedencia_h', m.antecedencia_h,
      'itens', coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'categoria', i.categoria, 'nome', i.nome, 'detalhe', i.detalhe,
                                                             'pacote', i.pacote, 'valor', public.mercado_preco(i.neto, m.comissao_pct),
                                                             'foto', i.foto, 'grupo', public.mercado_grupo(i.categoria))
                                 order by i.ordem, i.nome)
                           from public.mercado_produtos i where i.mercado = m.id and i.ativo), '[]'::jsonb))
    order by m.nome), '[]'::jsonb)
  from public.mercados m
  where m.ativo and not m.oculto and m.foto is not null
    and exists (select 1 from public.mercado_produtos i where i.mercado = m.id and i.ativo)
    and (p_data is null or not exists (select 1 from public.mercado_fechados f where f.mercado = m.id and f.data = p_data))
$$;
revoke all on function public.mercados_site(date) from public;
grant execute on function public.mercados_site(date) to anon, authenticated, service_role;

-- pedido: mesma conferência de antes + limite por grupo pelo número de pessoas
create or replace function public.tg_pedido_mercado()
returns trigger language plpgsql security definer set search_path to 'public' as $$
declare m public.mercados; tela boolean := auth.uid() is not null and not public.e_admin(); adm boolean := public.e_admin();
  it jsonb; pr public.mercado_produtos; q int; vi numeric := 0; ni numeric := 0; itens jsonb := '[]'::jsonb; vistos bigint[] := '{}'; un numeric;
  tot jsonb := '{}'::jsonb; g text;
begin
  if tg_op = 'UPDATE' then
    if tela and (new.mercado, new.mercado_itens, new.mercado_valor, new.mercado_neto, new.mercado_pct, new.mercado_repasse, new.mercado_repasse_em,
                 new.mercado_entregue_em, new.mercado_entregue_por)
        is distinct from (old.mercado, old.mercado_itens, old.mercado_valor, old.mercado_neto, old.mercado_pct, old.mercado_repasse, old.mercado_repasse_em,
                 old.mercado_entregue_em, old.mercado_entregue_por)
        and coalesce(current_setting('app.mercado_ok', true), '') <> '1' then
      new.mercado := old.mercado; new.mercado_itens := old.mercado_itens; new.mercado_valor := old.mercado_valor; new.mercado_neto := old.mercado_neto;
      new.mercado_pct := old.mercado_pct; new.mercado_repasse := old.mercado_repasse; new.mercado_repasse_em := old.mercado_repasse_em;
      new.mercado_entregue_em := old.mercado_entregue_em; new.mercado_entregue_por := old.mercado_entregue_por;
    end if;
    if (new.mercado, new.mercado_itens) is not distinct from (old.mercado, old.mercado_itens) then return new; end if; -- valor combinado fica
    if old.mercado_repasse is not null or old.mercado_entregue_em is not null then raise exception 'MERCADO_ENTREGUE'; end if;
  else
    new.mercado_repasse := null; new.mercado_repasse_em := null; new.mercado_entregue_em := null; new.mercado_entregue_por := null;
  end if;
  if new.mercado is null then
    new.mercado_itens := null; new.mercado_valor := null; new.mercado_neto := null; new.mercado_pct := null; return new;
  end if;
  select * into m from public.mercados where id = new.mercado;
  if m.id is null or not m.ativo or (m.oculto and not adm and auth.uid() is not null) then raise exception 'MERCADO_INDISPONIVEL'; end if;
  if m.user_id = new.cliente then raise exception 'MERCADO_INDISPONIVEL'; end if;
  if not adm then
    if public.mercado_tarde(m.id, new.data, new.horario, new.hora_ini::text) then raise exception 'MERCADO_TARDE'; end if;
    if exists (select 1 from public.mercado_fechados f where f.mercado = m.id and f.data = new.data) then raise exception 'MERCADO_FECHADO'; end if;
  end if;
  if new.mercado_itens is null or jsonb_typeof(new.mercado_itens) <> 'array' then raise exception 'MERCADO_ITENS'; end if;
  if jsonb_array_length(new.mercado_itens) < 1 or jsonb_array_length(new.mercado_itens) > 60 then raise exception 'MERCADO_ITENS'; end if;
  for it in select x from jsonb_array_elements(new.mercado_itens) x loop
    if jsonb_typeof(it) <> 'object' or coalesce(it->>'id', '') !~ '^\d{1,12}$' or coalesce(it->>'qtd', '') !~ '^\d{1,3}$' then raise exception 'MERCADO_ITENS'; end if;
    q := (it->>'qtd')::int;
    if q < 1 or q > 480 or ((it->>'id')::bigint = any(vistos)) then raise exception 'MERCADO_ITENS'; end if;
    select * into pr from public.mercado_produtos where id = (it->>'id')::bigint and mercado = m.id and ativo;
    if pr.id is null then raise exception 'MERCADO_ITENS'; end if;
    if q % pr.pacote <> 0 then raise exception 'MERCADO_PACOTE'; end if;
    vistos := vistos || pr.id;
    g := public.mercado_grupo(pr.categoria);
    tot := jsonb_set(tot, array[g], to_jsonb(coalesce((tot->>g)::int, 0) + q));
    un := public.mercado_preco(pr.neto, m.comissao_pct);
    itens := itens || jsonb_build_array(jsonb_build_object('id', pr.id, 'categoria', pr.categoria, 'nome', pr.nome, 'detalhe', pr.detalhe, 'qtd', q,
                                                           'pacote', pr.pacote, 'neto', pr.neto, 'valor', un));
    ni := ni + q * pr.neto; vi := vi + q * un;
  end loop;
  if not adm then
    for g in select jsonb_object_keys(tot) loop
      if (tot->>g)::int > public.mercado_limite(g, new.pessoas) then raise exception 'MERCADO_LIMITE'; end if;
    end loop;
    if vi < m.minimo then raise exception 'MERCADO_MINIMO'; end if;
  end if;
  if vi > 20000 then raise exception 'MERCADO_ITENS'; end if;
  new.mercado_itens := itens; new.mercado_pct := m.comissao_pct;
  new.mercado_neto := round(ni, 2); new.mercado_valor := round(vi, 2);
  return new;
end $$;
revoke all on function public.tg_pedido_mercado() from public, anon, authenticated;

-- catálogo padrão 2: categoria, nome, detalhe, líquido (= referência), pacote, ordem, foto
drop function if exists public._mercado_catalogo_padrao();
create function public._mercado_catalogo_padrao()
returns table (categoria text, nome text, detalhe text, neto numeric, pacote int, ordem int, foto text) language sql immutable as $$
  values
    ('cerveja', 'Corona long neck', '330 ml', 7.0, 6, 10, 'img/mercado/corona-ln.svg'),
    ('cerveja', 'Corona lata', '350 ml', 6.0, 6, 20, 'img/mercado/corona-lata.svg'),
    ('cerveja', 'Coronita', 'long neck 210 ml', 4.8, 6, 30, 'img/mercado/coronita.svg'),
    ('cerveja', 'Heineken long neck', '330 ml', 6.5, 6, 40, 'img/mercado/heineken-ln.svg'),
    ('cerveja', 'Heineken lata', '350 ml', 5.5, 6, 50, 'img/mercado/heineken-lata.svg'),
    ('cerveja', 'Stella Artois Pure Gold long neck', '330 ml', 6.5, 6, 60, 'img/mercado/stella-ln.svg'),
    ('cerveja', 'Stella Artois Pure Gold lata', '350 ml', 5.5, 6, 70, 'img/mercado/stella-lata.svg'),
    ('espumante', 'Chandon Brut', 'garrafa 750 ml', 110, 1, 210, 'img/mercado/chandon-brut.svg'),
    ('espumante', 'Chandon Brut Rosé', 'garrafa 750 ml', 120, 1, 220, 'img/mercado/chandon-rose.svg'),
    ('espumante', 'Bottega Gold', 'Prosecco DOC Brut · 750 ml', 299, 1, 230, 'img/mercado/bottega-gold.svg'),
    ('espumante', 'Bottega Rose Gold', 'espumante rosé Pinot Nero · 750 ml', 299, 1, 240, 'img/mercado/bottega-rose-gold.svg'),
    ('espumante', 'Bottega Millesimato Brut', 'Prosecco · 750 ml', 89, 1, 250, 'img/mercado/bottega-millesimato.svg'),
    ('vinho_branco', 'Norton Porteño Chardonnay', 'Argentina · 750 ml', 29.9, 1, 310, 'img/mercado/vb-porteno.svg'),
    ('vinho_branco', 'Alfredo Roca Alma Inquieta White Malbec', 'Argentina · 750 ml', 69, 1, 320, 'img/mercado/vb-alfredo-roca.svg'),
    ('vinho_branco', 'Corbelli Pinot Grigio', 'Itália · 750 ml', 79, 1, 330, 'img/mercado/vb-corbelli.svg'),
    ('vinho_branco', 'Patriarche Héritage Blanc', 'França · 750 ml', 79, 1, 340, 'img/mercado/vb-patriarche.svg'),
    ('vinho_branco', 'Moillard Chablis Coquillage', 'França · 750 ml', 369, 1, 350, 'img/mercado/vb-chablis.svg'),
    ('vinho_rose', 'Patriarche Héritage Rosé', 'França · 750 ml', 59.9, 1, 410, 'img/mercado/vr-patriarche.svg'),
    ('gin', 'Gin Beefeater', 'garrafa 750 ml', 110, 1, 510, 'img/mercado/gin-beefeater.svg'),
    ('gin', 'Gin Tanqueray', 'garrafa 750 ml', 130, 1, 520, 'img/mercado/gin-tanqueray.svg'),
    ('gin', 'Gin Bombay Sapphire', 'garrafa 750 ml', 130, 1, 530, 'img/mercado/gin-bombay.svg'),
    ('gin', 'Gin Gordon''s', 'garrafa 750 ml', 75, 1, 540, 'img/mercado/gin-gordons.svg'),
    ('vodka', 'Vodka Smirnoff', 'garrafa 998 ml', 40, 1, 610, 'img/mercado/vodka-smirnoff.svg'),
    ('vodka', 'Vodka Absolut', 'garrafa 1 L', 95, 1, 620, 'img/mercado/vodka-absolut.svg'),
    ('vodka', 'Vodka Cîroc', 'garrafa 750 ml', 220, 1, 630, 'img/mercado/vodka-ciroc.svg'),
    ('vodka', 'Vodka Belvedere', 'garrafa 700 ml', 200, 1, 640, 'img/mercado/vodka-belvedere.svg'),
    ('vodka', 'Vodka Grey Goose', 'garrafa 750 ml', 230, 1, 650, 'img/mercado/vodka-grey-goose.svg'),
    ('whisky', 'Johnnie Walker Red Label', 'garrafa 1 L', 100, 1, 710, 'img/mercado/whisky-red.svg'),
    ('whisky', 'Johnnie Walker Black Label', 'garrafa 1 L', 200, 1, 720, 'img/mercado/whisky-black.svg'),
    ('whisky', 'Chivas Regal 12 anos', 'garrafa 1 L', 190, 1, 730, 'img/mercado/whisky-chivas.svg'),
    ('whisky', 'Jack Daniel''s', 'garrafa 1 L', 160, 1, 740, 'img/mercado/whisky-jack.svg'),
    ('destilado', 'Aperol', 'garrafa 750 ml', 55, 1, 810, 'img/mercado/aperol.svg'),
    ('destilado', 'Rum Bacardi Carta Blanca', 'garrafa 980 ml', 45, 1, 820, 'img/mercado/rum-bacardi.svg'),
    ('sem_alcool', 'Coca-Cola lata', '350 ml', 4.5, 6, 910, 'img/mercado/coca-lata.svg'),
    ('sem_alcool', 'Guaraná Antarctica lata', '350 ml', 4, 6, 920, 'img/mercado/guarana-lata.svg'),
    ('sem_alcool', 'Água tônica Schweppes lata', '350 ml', 4.5, 6, 930, 'img/mercado/tonica-lata.svg'),
    ('sem_alcool', 'Red Bull lata', '250 ml', 10, 4, 940, 'img/mercado/redbull-lata.svg'),
    ('carne', 'Picanha', '1 kg', 90, 1, 1010, 'img/mercado/picanha.svg'),
    ('carne', 'Fraldinha', '1 kg', 60, 1, 1020, 'img/mercado/fraldinha.svg'),
    ('carne', 'Linguiça toscana', '1 kg', 30, 1, 1030, 'img/mercado/linguica.svg'),
    ('carne', 'Coração de frango', '1 kg', 40, 1, 1040, 'img/mercado/coracao.svg'),
    ('carne', 'Pão de alho', 'pacote', 20, 1, 1050, 'img/mercado/pao-de-alho.svg'),
    ('petisco', 'Batata chips', 'pacote 100 g', 12, 1, 1110, 'img/mercado/chips.svg'),
    ('petisco', 'Amendoim japonês', 'pacote 150 g', 9, 1, 1120, 'img/mercado/amendoim.svg'),
    ('petisco', 'Mix de castanhas', 'pacote 200 g', 25, 1, 1130, 'img/mercado/castanhas.svg')
$$;
revoke all on function public._mercado_catalogo_padrao() from public, anon, authenticated;

create or replace function public._mercado_catalogo_inicial(m uuid)
returns void language plpgsql security definer set search_path to 'public' as $$
begin
  if exists (select 1 from public.mercado_produtos where mercado = m) then return; end if;
  insert into public.mercado_produtos (mercado, categoria, nome, detalhe, neto, ref, pacote, ordem, foto)
    select m, c.categoria, c.nome, c.detalhe, c.neto, c.neto, c.pacote, c.ordem, c.foto from public._mercado_catalogo_padrao() c;
end $$;
revoke all on function public._mercado_catalogo_inicial(uuid) from public, anon, authenticated;

-- mercados ainda escondidos (o Duo Market): aplica o catálogo 2 inteiro (o preço ainda não foi revisado pelo mercado).
-- Visíveis: só põe foto e referência nos itens com o mesmo nome (o preço é do mercado).
do $$
declare m record;
begin
  for m in select id, oculto from public.mercados loop
    if m.oculto then
      update public.mercado_produtos set ativo = false
       where mercado = m.id and ativo and nome not in (select nome from public._mercado_catalogo_padrao());
      update public.mercado_produtos p set categoria = c.categoria, detalhe = c.detalhe, neto = c.neto, ref = c.neto, pacote = c.pacote, ordem = c.ordem,
                                           foto = c.foto, ativo = true
        from public._mercado_catalogo_padrao() c where p.mercado = m.id and p.nome = c.nome;
      insert into public.mercado_produtos (mercado, categoria, nome, detalhe, neto, ref, pacote, ordem, foto)
        select m.id, c.categoria, c.nome, c.detalhe, c.neto, c.neto, c.pacote, c.ordem, c.foto from public._mercado_catalogo_padrao() c
         where not exists (select 1 from public.mercado_produtos p where p.mercado = m.id and p.nome = c.nome);
    else
      update public.mercado_produtos p set foto = c.foto, ref = coalesce(p.ref, c.neto)
        from public._mercado_catalogo_padrao() c where p.mercado = m.id and p.nome = c.nome;
    end if;
  end loop;
end $$;
-- item sem referência (criado antes): a referência é o preço de hoje
update public.mercado_produtos set ref = neto where ref is null;

-- página de pagamento: o limite por pessoas volta como erro 'limite'
create or replace function public.mercado_pedido(pid bigint, p_mercado uuid, p_itens jsonb default '[]'::jsonb)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare p public.pedidos; m public.mercados;
begin
  if coalesce(auth.role(), '') <> 'service_role' and current_user not in ('postgres', 'service_role') then raise exception 'Sem acesso'; end if;
  select * into p from public.pedidos where id = pid for update;
  if p.id is null then return jsonb_build_object('erro', 'pedido'); end if;
  if p.status <> 'pendente' then return jsonb_build_object('erro', 'status'); end if;
  if p.comprovante_em is not null
     or exists (select 1 from public.pagamentos_pp x where x.pedido = pid and (x.pago_em is not null or x.captura is not null or x.order_id is not null))
     or exists (select 1 from public.pagamentos_asaas a where a.pedido = pid and a.pago_em is not null) then return jsonb_build_object('erro', 'pago'); end if;
  if exists (select 1 from public.anotacoes a where a.bloqueio_id = p.bloqueio_id and a.grupo is not null) then return jsonb_build_object('erro', 'grupo'); end if;
  if p_mercado is not null then
    select * into m from public.mercados where id = p_mercado;
    if m.id is null or not m.ativo or m.oculto then return jsonb_build_object('erro', 'indisponivel'); end if;
    -- servidor não é administrador: prazo, dia fechado e mínimo valem aqui também
    if public.mercado_tarde(m.id, p.data, p.horario, p.hora_ini::text) then return jsonb_build_object('erro', 'tarde'); end if;
  end if;
  if p.mercado is not distinct from p_mercado and (p_mercado is null or coalesce(p_itens, '[]'::jsonb) = (
       select coalesce(jsonb_agg(jsonb_build_object('id', x->'id', 'qtd', x->'qtd')), '[]'::jsonb) from jsonb_array_elements(coalesce(p.mercado_itens, '[]'::jsonb)) x)) then
    return jsonb_build_object('ok', true, 'valor', p.mercado_valor);
  end if;
  begin
    perform set_config('app.mercado_ok', '1', true);
    update public.pedidos set mercado = p_mercado, mercado_itens = case when p_mercado is null then null else coalesce(p_itens, '[]'::jsonb) end, atualizado_em = now()
     where id = pid returning * into p;
    perform set_config('app.mercado_ok', '', true);
  exception when raise_exception then
    perform set_config('app.mercado_ok', '', true);
    return jsonb_build_object('erro', case when sqlerrm like 'MERCADO_TARDE%' then 'tarde' when sqlerrm like 'MERCADO_FECHADO%' then 'fechado'
      when sqlerrm like 'MERCADO_MINIMO%' then 'minimo' when sqlerrm like 'MERCADO_LIMITE%' then 'limite' when sqlerrm like 'MERCADO_PACOTE%' then 'pacote' when sqlerrm like 'MERCADO_ITENS%' then 'itens' else 'indisponivel' end);
  end;
  return jsonb_build_object('ok', true, 'valor', p.mercado_valor);
end $$;
revoke all on function public.mercado_pedido(bigint, uuid, jsonb) from public, anon, authenticated;
