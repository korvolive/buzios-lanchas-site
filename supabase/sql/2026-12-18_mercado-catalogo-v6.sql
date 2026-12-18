-- publicar: auto
-- Rodrigo 18/12: Corona Cero e Heineken 0.0 (só long neck), Heineken long neck pequena; espumante Freixenet 0,0%; Red Bull comum, Zero, Melancia e Tropical (de 4 em 4); Stella Artois e Budweiser (long neck e lata), Red Stripe long neck;
-- cachaças Sagatiba e 51; licores 43, 43 Chocolate e Baileys; whisky Gold Label, Ballantine's, Ballantine's 12, Buchanan's 12 e Macallan 12.
-- Preços iniciais = média de mercado (o Thiago ajusta). Novas categorias cachaca e licor (contam como destilado no limite). Idempotente.

alter table public.mercado_produtos drop constraint if exists mercado_produtos_categoria_check;
alter table public.mercado_produtos add constraint mercado_produtos_categoria_check check (categoria in
  ('cerveja', 'espumante', 'vinho_branco', 'vinho_rose', 'vinho', 'gin', 'vodka', 'whisky', 'cachaca', 'licor', 'destilado', 'sem_alcool', 'carne', 'petisco', 'outro'));

create or replace function public.mercado_grupo(categoria text)
returns text language sql immutable as $$
  select case
    when categoria = 'cerveja' then 'cerveja'
    when categoria in ('espumante', 'vinho_branco', 'vinho_rose', 'vinho') then 'vinho'
    when categoria in ('gin', 'vodka', 'whisky', 'cachaca', 'licor', 'destilado') then 'destilado'
    when categoria = 'sem_alcool' then 'sem_alcool'
    when categoria = 'carne' then 'carne'
    else 'petisco' end
$$;
grant execute on function public.mercado_grupo(text) to anon, authenticated, service_role;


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
  if p_categoria is null or p_categoria not in ('cerveja', 'espumante', 'vinho_branco', 'vinho_rose', 'vinho', 'gin', 'vodka', 'whisky', 'cachaca', 'licor', 'destilado',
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

drop function if exists public._mercado_catalogo_padrao();
create function public._mercado_catalogo_padrao()
returns table (categoria text, nome text, detalhe text, neto numeric, pacote int, ordem int, foto text) language sql immutable as $$
  values
    ('cerveja', 'Corona long neck', '330 ml', 7.0, 6, 10, 'img/mercado/corona-ln.svg'),
    ('cerveja', 'Corona lata', '350 ml', 6.0, 6, 20, 'img/mercado/corona-lata.svg'),
    ('cerveja', 'Coronita', 'long neck 210 ml', 4.8, 6, 30, 'img/mercado/coronita.svg'),
    ('cerveja', 'Corona Cero long neck (sem álcool)', '330 ml', 7.0, 6, 35, 'img/mercado/corona-cero.svg'),
    ('cerveja', 'Heineken long neck', '330 ml', 6.5, 6, 40, 'img/mercado/heineken-ln.svg'),
    ('cerveja', 'Heineken lata', '350 ml', 5.5, 6, 50, 'img/mercado/heineken-lata.svg'),
    ('cerveja', 'Heineken long neck pequena', '250 ml', 5.0, 6, 52, 'img/mercado/heineken-mini.svg'),
    ('cerveja', 'Heineken 0.0 long neck (sem álcool)', '330 ml', 6.5, 6, 55, 'img/mercado/heineken-zero.svg'),
    ('cerveja', 'Stella Artois Pure Gold long neck', '330 ml', 6.5, 6, 60, 'img/mercado/stella-ln.svg'),
    ('cerveja', 'Stella Artois Pure Gold lata', '350 ml', 5.5, 6, 70, 'img/mercado/stella-lata.svg'),
    ('cerveja', 'Stella Artois long neck', '330 ml', 6.0, 6, 72, 'img/mercado/stella-normal-ln.svg'),
    ('cerveja', 'Stella Artois lata', '350 ml', 5.0, 6, 74, 'img/mercado/stella-normal-lata.svg'),
    ('cerveja', 'Budweiser long neck', '330 ml', 5.5, 6, 76, 'img/mercado/budweiser-ln.svg'),
    ('cerveja', 'Budweiser lata', '350 ml', 4.8, 6, 78, 'img/mercado/budweiser-lata.svg'),
    ('cerveja', 'Red Stripe long neck', '355 ml', 7.5, 6, 79, 'img/mercado/red-stripe-ln.svg'),
    ('espumante', 'Chandon Réserve Brut', 'garrafa 750 ml', 129, 1, 210, 'img/mercado/chandon-brut.svg'),
    ('espumante', 'Chandon Brut Rosé', 'garrafa 750 ml', 139, 1, 220, 'img/mercado/chandon-rose.svg'),
    ('espumante', 'Bottega Gold', 'Prosecco DOC Brut · 750 ml', 299, 1, 230, 'img/mercado/bottega-gold.svg'),
    ('espumante', 'Bottega Rose Gold', 'espumante rosé Pinot Nero · 750 ml', 299, 1, 240, 'img/mercado/bottega-rose-gold.svg'),
    ('espumante', 'Bottega Millesimato Brut', 'Prosecco · 750 ml', 89, 1, 250, 'img/mercado/bottega-millesimato.svg'),
    ('espumante', 'Veuve du Vernay Brut', 'França · 750 ml', 59.9, 1, 260, 'img/mercado/veuve-brut.svg'),
    ('espumante', 'Veuve du Vernay Brut Rosé', 'França · 750 ml', 69.9, 1, 270, 'img/mercado/veuve-rose.svg'),
    ('espumante', 'Freixenet 0,0% (sem álcool)', 'Espanha · 750 ml', 70, 1, 280, 'img/mercado/freixenet-zero.svg'),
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
    ('whisky', 'Johnnie Walker Gold Label Reserve', 'garrafa 750 ml', 280, 1, 725, 'img/mercado/whisky-gold.svg'),
    ('whisky', 'Chivas Regal 12 anos', 'garrafa 1 L', 190, 1, 730, 'img/mercado/whisky-chivas.svg'),
    ('whisky', 'Jack Daniel''s', 'garrafa 1 L', 160, 1, 740, 'img/mercado/whisky-jack.svg'),
    ('whisky', 'Ballantine''s Finest', 'garrafa 1 L', 85, 1, 750, 'img/mercado/whisky-ballantines.svg'),
    ('whisky', 'Ballantine''s 12 anos', 'garrafa 1 L', 170, 1, 760, 'img/mercado/whisky-ballantines12.svg'),
    ('whisky', 'Buchanan''s 12 anos', 'garrafa 1 L', 220, 1, 770, 'img/mercado/whisky-buchanans.svg'),
    ('whisky', 'The Macallan 12 anos Double Cask', 'garrafa 700 ml', 650, 1, 780, 'img/mercado/whisky-macallan.svg'),
    ('cachaca', 'Cachaça Sagatiba Pura', 'garrafa 700 ml', 45, 1, 790, 'img/mercado/cachaca-sagatiba.svg'),
    ('cachaca', 'Cachaça 51', 'garrafa 965 ml', 15, 1, 795, 'img/mercado/cachaca-51.svg'),
    ('licor', 'Licor 43', 'garrafa 700 ml', 150, 1, 800, 'img/mercado/licor-43.svg'),
    ('licor', 'Licor 43 Chocolate', 'garrafa 700 ml', 160, 1, 802, 'img/mercado/licor-43-chocolate.svg'),
    ('licor', 'Baileys', 'garrafa 750 ml', 120, 1, 804, 'img/mercado/licor-baileys.svg'),
    ('destilado', 'Aperol', 'garrafa 750 ml', 55, 1, 810, 'img/mercado/aperol.svg'),
    ('destilado', 'Rum Bacardi Carta Blanca', 'garrafa 980 ml', 45, 1, 820, 'img/mercado/rum-bacardi.svg'),
    ('sem_alcool', 'Coca-Cola lata', '350 ml', 4.5, 6, 910, 'img/mercado/coca-lata.svg'),
    ('sem_alcool', 'Guaraná Antarctica lata', '350 ml', 4, 6, 920, 'img/mercado/guarana-lata.svg'),
    ('sem_alcool', 'Água tônica Schweppes lata', '350 ml', 4.5, 6, 930, 'img/mercado/tonica-lata.svg'),
    ('sem_alcool', 'Red Bull', 'lata 250 ml', 10, 4, 940, 'img/mercado/redbull-lata.svg'),
    ('sem_alcool', 'Red Bull Zero', 'lata 250 ml', 10, 4, 942, 'img/mercado/redbull-zero.svg'),
    ('sem_alcool', 'Red Bull Melancia', 'lata 250 ml', 10, 4, 944, 'img/mercado/redbull-melancia.svg'),
    ('sem_alcool', 'Red Bull Tropical', 'lata 250 ml', 10, 4, 946, 'img/mercado/redbull-tropical.svg'),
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
