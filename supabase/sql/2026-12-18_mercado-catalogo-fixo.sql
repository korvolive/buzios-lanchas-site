-- publicar: auto
-- Catálogo fixo do mercado (Rodrigo 2026-12-18): a Búzios Lanchas escolhe os produtos (cerveja só em lata: Heineken, Stella,
-- Corona, Budweiser, Amstel e Heineken 0.0); o mercado só ajusta o preço líquido de cada um. Preços iniciais = média de mercado.
-- Idempotente.

-- o mercado só muda o preço; criar, renomear, trocar pacote/categoria ou tirar do catálogo = só o administrador
create or replace function public.mercado_produto_salvar(p_id bigint, p_categoria text, p_nome text, p_detalhe text, p_neto numeric, p_pacote int,
                                                         p_ativo boolean default true, p_mercado uuid default null)
returns bigint language plpgsql security definer set search_path to 'public' as $$
declare m uuid := coalesce(p_mercado, public._mercado_meu()); v_id bigint; i public.mercado_produtos;
begin
  if m is null or not public.pode_mercado(m) then raise exception 'SEM_PERMISSAO'; end if;
  if p_id is not null then
    select * into i from public.mercado_produtos where id = p_id and mercado = m;
    if i.id is null then raise exception 'NAO_E_SEU'; end if;
  end if;
  if not public.e_admin() then
    if p_id is null or not coalesce(p_ativo, true) then raise exception 'SO_ADMIN'; end if;
    if p_neto is null or p_neto < 0.5 or p_neto > 5000 then raise exception 'PRECO'; end if;
    update public.mercado_produtos set neto = round(p_neto, 2) where id = p_id;
    return p_id;
  end if;
  if p_id is not null and not coalesce(p_ativo, true) then
    update public.mercado_produtos set ativo = false where id = p_id; return p_id;
  end if;
  if length(btrim(coalesce(p_nome, ''))) < 2 then raise exception 'NOME'; end if;
  if p_categoria is null or p_categoria not in ('cerveja', 'gin', 'vodka', 'whisky', 'destilado', 'espumante', 'vinho', 'sem_alcool', 'carne', 'petisco', 'outro') then raise exception 'CATEGORIA'; end if;
  if p_neto is null or p_neto < 0.5 or p_neto > 5000 then raise exception 'PRECO'; end if;
  if p_pacote is null or p_pacote < 1 or p_pacote > 48 then raise exception 'PACOTE'; end if;
  if p_id is null then
    if (select count(*) from public.mercado_produtos where mercado = m and ativo) >= 150 then raise exception 'LIMITE'; end if;
    insert into public.mercado_produtos (mercado, categoria, nome, detalhe, neto, pacote, ordem)
      values (m, p_categoria, left(btrim(p_nome), 60), nullif(left(btrim(coalesce(p_detalhe, '')), 60), ''), round(p_neto, 2), p_pacote,
              coalesce((select max(ordem) from public.mercado_produtos where mercado = m), 0) + 10)
      returning id into v_id;
    return v_id;
  end if;
  update public.mercado_produtos set categoria = p_categoria, nome = left(btrim(p_nome), 60), detalhe = nullif(left(btrim(coalesce(p_detalhe, '')), 60), ''),
    neto = round(p_neto, 2), pacote = p_pacote, ativo = true where id = p_id;
  return p_id;
end $$;
revoke all on function public.mercado_produto_salvar(bigint, text, text, text, numeric, int, boolean, uuid) from public, anon;
grant execute on function public.mercado_produto_salvar(bigint, text, text, text, numeric, int, boolean, uuid) to authenticated;

-- catálogo padrão (novos mercados e ajuste dos já criados): nome, categoria, detalhe, líquido, pacote, ordem
create or replace function public._mercado_catalogo_padrao()
returns table (categoria text, nome text, detalhe text, neto numeric, pacote int, ordem int) language sql immutable as $$
  values
    ('cerveja', 'Heineken lata', '350 ml', 5.5, 6, 10),
    ('cerveja', 'Stella Artois lata', '350 ml', 5.5, 6, 20),
    ('cerveja', 'Corona lata', '350 ml', 6.0, 6, 30),
    ('cerveja', 'Budweiser lata', '350 ml', 4.8, 6, 40),
    ('cerveja', 'Amstel lata', '350 ml', 4.5, 6, 50),
    ('cerveja', 'Heineken 0.0 lata (sem álcool)', '350 ml', 5.5, 6, 60),
    ('gin', 'Gin Beefeater', 'garrafa 750 ml', 110, 1, 110),
    ('gin', 'Gin Tanqueray', 'garrafa 750 ml', 130, 1, 120),
    ('gin', 'Gin Bombay Sapphire', 'garrafa 750 ml', 130, 1, 130),
    ('gin', 'Gin Gordon''s', 'garrafa 750 ml', 75, 1, 140),
    ('vodka', 'Vodka Smirnoff', 'garrafa 998 ml', 40, 1, 210),
    ('vodka', 'Vodka Absolut', 'garrafa 1 L', 95, 1, 220),
    ('vodka', 'Vodka Cîroc', 'garrafa 750 ml', 220, 1, 230),
    ('vodka', 'Vodka Belvedere', 'garrafa 700 ml', 200, 1, 240),
    ('vodka', 'Vodka Grey Goose', 'garrafa 750 ml', 230, 1, 250),
    ('whisky', 'Johnnie Walker Red Label', 'garrafa 1 L', 100, 1, 310),
    ('whisky', 'Johnnie Walker Black Label', 'garrafa 1 L', 200, 1, 320),
    ('whisky', 'Chivas Regal 12 anos', 'garrafa 1 L', 190, 1, 330),
    ('whisky', 'Jack Daniel''s', 'garrafa 1 L', 160, 1, 340),
    ('espumante', 'Chandon Brut', 'garrafa 750 ml', 110, 1, 410),
    ('destilado', 'Aperol', 'garrafa 750 ml', 55, 1, 510),
    ('destilado', 'Rum Bacardi Carta Blanca', 'garrafa 980 ml', 45, 1, 520),
    ('sem_alcool', 'Coca-Cola lata', '350 ml', 4.5, 6, 610),
    ('sem_alcool', 'Guaraná Antarctica lata', '350 ml', 4, 6, 620),
    ('sem_alcool', 'Água tônica Schweppes lata', '350 ml', 4.5, 6, 630),
    ('sem_alcool', 'Red Bull lata', '250 ml', 10, 4, 640),
    ('carne', 'Picanha', '1 kg', 90, 1, 710),
    ('carne', 'Fraldinha', '1 kg', 60, 1, 720),
    ('carne', 'Linguiça toscana', '1 kg', 30, 1, 730),
    ('carne', 'Coração de frango', '1 kg', 40, 1, 740),
    ('carne', 'Pão de alho', 'pacote', 20, 1, 750),
    ('petisco', 'Batata chips', 'pacote 100 g', 12, 1, 810),
    ('petisco', 'Amendoim japonês', 'pacote 150 g', 9, 1, 820),
    ('petisco', 'Mix de castanhas', 'pacote 200 g', 25, 1, 830)
$$;
revoke all on function public._mercado_catalogo_padrao() from public, anon, authenticated;

create or replace function public._mercado_catalogo_inicial(m uuid)
returns void language plpgsql security definer set search_path to 'public' as $$
begin
  if exists (select 1 from public.mercado_produtos where mercado = m) then return; end if;
  insert into public.mercado_produtos (mercado, categoria, nome, detalhe, neto, pacote, ordem)
    select m, c.categoria, c.nome, c.detalhe, c.neto, c.pacote, c.ordem from public._mercado_catalogo_padrao() c;
end $$;
revoke all on function public._mercado_catalogo_inicial(uuid) from public, anon, authenticated;

-- mercados que ainda estão escondidos (o Duo Market): troca as cervejas long neck pelas latas e põe os preços de média de mercado.
-- Só mexe em quem está oculto (antes de ir para o site); depois disso o preço é do mercado.
do $$
declare m record;
begin
  for m in select id from public.mercados where oculto loop
    update public.mercado_produtos set ativo = false
     where mercado = m.id and ativo and nome not in (select nome from public._mercado_catalogo_padrao());
    update public.mercado_produtos p set categoria = c.categoria, detalhe = c.detalhe, neto = c.neto, pacote = c.pacote, ordem = c.ordem, ativo = true
      from public._mercado_catalogo_padrao() c where p.mercado = m.id and p.nome = c.nome;
    insert into public.mercado_produtos (mercado, categoria, nome, detalhe, neto, pacote, ordem)
      select m.id, c.categoria, c.nome, c.detalhe, c.neto, c.pacote, c.ordem from public._mercado_catalogo_padrao() c
       where not exists (select 1 from public.mercado_produtos p where p.mercado = m.id and p.nome = c.nome);
  end loop;
end $$;
