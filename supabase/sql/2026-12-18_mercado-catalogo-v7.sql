-- publicar: auto
-- Rodrigo 18/12: salgadinhos da prateleira do Duo (Ruffles, Doritos, Cheetos, Cebolitos, Fandangos, Takis, Lay's, Lay's Sensações, Stiksy) no lugar da "Batata chips";
-- champagnes Moët & Chandon Impérial Brut, Moët Rosé Impérial e Veuve Clicquot Brut.
-- Preços: itens sem etiqueta do Thiago = média da internet + ~15-20% (Búzios é cara). Os de etiqueta (vinhos, Chandon, Bottega, Veuve du Vernay) ficam iguais.
-- O Thiago ajusta depois (60% a 200% da referência). Idempotente: só reescreve preço de mercado ainda escondido.

drop function if exists public._mercado_catalogo_padrao();
create function public._mercado_catalogo_padrao()
returns table (categoria text, nome text, detalhe text, neto numeric, pacote int, ordem int, foto text) language sql immutable as $$
  values
    ('cerveja', 'Corona long neck', '330 ml', 8.5, 6, 10, 'img/mercado/corona-ln.svg'),
    ('cerveja', 'Corona lata', '350 ml', 7.0, 6, 20, 'img/mercado/corona-lata.svg'),
    ('cerveja', 'Coronita', 'long neck 210 ml', 5.8, 6, 30, 'img/mercado/coronita.svg'),
    ('cerveja', 'Corona Cero long neck (sem álcool)', '330 ml', 8.5, 6, 35, 'img/mercado/corona-cero.svg'),
    ('cerveja', 'Heineken long neck', '330 ml', 7.8, 6, 40, 'img/mercado/heineken-ln.svg'),
    ('cerveja', 'Heineken lata', '350 ml', 6.5, 6, 50, 'img/mercado/heineken-lata.svg'),
    ('cerveja', 'Heineken long neck pequena', '250 ml', 5.9, 6, 52, 'img/mercado/heineken-mini.svg'),
    ('cerveja', 'Heineken 0.0 long neck (sem álcool)', '330 ml', 7.8, 6, 55, 'img/mercado/heineken-zero.svg'),
    ('cerveja', 'Stella Artois Pure Gold long neck', '330 ml', 7.8, 6, 60, 'img/mercado/stella-ln.svg'),
    ('cerveja', 'Stella Artois Pure Gold lata', '350 ml', 6.5, 6, 70, 'img/mercado/stella-lata.svg'),
    ('cerveja', 'Stella Artois long neck', '330 ml', 7.0, 6, 72, 'img/mercado/stella-normal-ln.svg'),
    ('cerveja', 'Stella Artois lata', '350 ml', 5.9, 6, 74, 'img/mercado/stella-normal-lata.svg'),
    ('cerveja', 'Budweiser long neck', '330 ml', 6.5, 6, 76, 'img/mercado/budweiser-ln.svg'),
    ('cerveja', 'Budweiser lata', '350 ml', 5.7, 6, 78, 'img/mercado/budweiser-lata.svg'),
    ('cerveja', 'Red Stripe long neck', '355 ml', 8.9, 6, 79, 'img/mercado/red-stripe-ln.svg'),
    ('espumante', 'Chandon Réserve Brut', 'garrafa 750 ml', 129, 1, 210, 'img/mercado/chandon-brut.svg'),
    ('espumante', 'Chandon Brut Rosé', 'garrafa 750 ml', 139, 1, 220, 'img/mercado/chandon-rose.svg'),
    ('espumante', 'Bottega Gold', 'Prosecco DOC Brut · 750 ml', 299, 1, 230, 'img/mercado/bottega-gold.svg'),
    ('espumante', 'Bottega Rose Gold', 'espumante rosé Pinot Nero · 750 ml', 299, 1, 240, 'img/mercado/bottega-rose-gold.svg'),
    ('espumante', 'Bottega Millesimato Brut', 'Prosecco · 750 ml', 89, 1, 250, 'img/mercado/bottega-millesimato.svg'),
    ('espumante', 'Veuve du Vernay Brut', 'França · 750 ml', 59.9, 1, 260, 'img/mercado/veuve-brut.svg'),
    ('espumante', 'Veuve du Vernay Brut Rosé', 'França · 750 ml', 69.9, 1, 270, 'img/mercado/veuve-rose.svg'),
    ('espumante', 'Freixenet 0,0% (sem álcool)', 'Espanha · 750 ml', 82, 1, 280, 'img/mercado/freixenet-zero.svg'),
    ('espumante', 'Moët & Chandon Impérial Brut', 'Champagne, França · 750 ml', 590, 1, 282, 'img/mercado/moet-brut.svg'),
    ('espumante', 'Moët & Chandon Rosé Impérial', 'Champagne, França · 750 ml', 720, 1, 284, 'img/mercado/moet-rose.svg'),
    ('espumante', 'Veuve Clicquot Brut', 'Champagne, França · 750 ml', 650, 1, 286, 'img/mercado/clicquot-brut.svg'),
    ('vinho_branco', 'Norton Porteño Chardonnay', 'Argentina · 750 ml', 29.9, 1, 310, 'img/mercado/vb-porteno.svg'),
    ('vinho_branco', 'Alfredo Roca Alma Inquieta White Malbec', 'Argentina · 750 ml', 69, 1, 320, 'img/mercado/vb-alfredo-roca.svg'),
    ('vinho_branco', 'Corbelli Pinot Grigio', 'Itália · 750 ml', 79, 1, 330, 'img/mercado/vb-corbelli.svg'),
    ('vinho_branco', 'Patriarche Héritage Blanc', 'França · 750 ml', 79, 1, 340, 'img/mercado/vb-patriarche.svg'),
    ('vinho_branco', 'Moillard Chablis Coquillage', 'França · 750 ml', 369, 1, 350, 'img/mercado/vb-chablis.svg'),
    ('vinho_rose', 'Patriarche Héritage Rosé', 'França · 750 ml', 59.9, 1, 410, 'img/mercado/vr-patriarche.svg'),
    ('gin', 'Gin Beefeater', 'garrafa 750 ml', 129, 1, 510, 'img/mercado/gin-beefeater.svg'),
    ('gin', 'Gin Tanqueray', 'garrafa 750 ml', 155, 1, 520, 'img/mercado/gin-tanqueray.svg'),
    ('gin', 'Gin Bombay Sapphire', 'garrafa 750 ml', 155, 1, 530, 'img/mercado/gin-bombay.svg'),
    ('gin', 'Gin Gordon''s', 'garrafa 750 ml', 89, 1, 540, 'img/mercado/gin-gordons.svg'),
    ('vodka', 'Vodka Smirnoff', 'garrafa 998 ml', 48, 1, 610, 'img/mercado/vodka-smirnoff.svg'),
    ('vodka', 'Vodka Absolut', 'garrafa 1 L', 112, 1, 620, 'img/mercado/vodka-absolut.svg'),
    ('vodka', 'Vodka Cîroc', 'garrafa 750 ml', 259, 1, 630, 'img/mercado/vodka-ciroc.svg'),
    ('vodka', 'Vodka Belvedere', 'garrafa 700 ml', 235, 1, 640, 'img/mercado/vodka-belvedere.svg'),
    ('vodka', 'Vodka Grey Goose', 'garrafa 750 ml', 270, 1, 650, 'img/mercado/vodka-grey-goose.svg'),
    ('whisky', 'Johnnie Walker Red Label', 'garrafa 1 L', 118, 1, 710, 'img/mercado/whisky-red.svg'),
    ('whisky', 'Johnnie Walker Black Label', 'garrafa 1 L', 235, 1, 720, 'img/mercado/whisky-black.svg'),
    ('whisky', 'Johnnie Walker Gold Label Reserve', 'garrafa 750 ml', 330, 1, 725, 'img/mercado/whisky-gold.svg'),
    ('whisky', 'Chivas Regal 12 anos', 'garrafa 1 L', 225, 1, 730, 'img/mercado/whisky-chivas.svg'),
    ('whisky', 'Jack Daniel''s', 'garrafa 1 L', 189, 1, 740, 'img/mercado/whisky-jack.svg'),
    ('whisky', 'Ballantine''s Finest', 'garrafa 1 L', 99, 1, 750, 'img/mercado/whisky-ballantines.svg'),
    ('whisky', 'Ballantine''s 12 anos', 'garrafa 1 L', 199, 1, 760, 'img/mercado/whisky-ballantines12.svg'),
    ('whisky', 'Buchanan''s 12 anos', 'garrafa 1 L', 259, 1, 770, 'img/mercado/whisky-buchanans.svg'),
    ('whisky', 'The Macallan 12 anos Double Cask', 'garrafa 700 ml', 769, 1, 780, 'img/mercado/whisky-macallan.svg'),
    ('cachaca', 'Cachaça Sagatiba Pura', 'garrafa 700 ml', 53, 1, 790, 'img/mercado/cachaca-sagatiba.svg'),
    ('cachaca', 'Cachaça 51', 'garrafa 965 ml', 18, 1, 795, 'img/mercado/cachaca-51.svg'),
    ('licor', 'Licor 43', 'garrafa 700 ml', 177, 1, 800, 'img/mercado/licor-43.svg'),
    ('licor', 'Licor 43 Chocolate', 'garrafa 700 ml', 189, 1, 802, 'img/mercado/licor-43-chocolate.svg'),
    ('licor', 'Baileys', 'garrafa 750 ml', 142, 1, 804, 'img/mercado/licor-baileys.svg'),
    ('destilado', 'Aperol', 'garrafa 750 ml', 65, 1, 810, 'img/mercado/aperol.svg'),
    ('destilado', 'Rum Bacardi Carta Blanca', 'garrafa 980 ml', 53, 1, 820, 'img/mercado/rum-bacardi.svg'),
    ('sem_alcool', 'Coca-Cola lata', '350 ml', 5.5, 6, 910, 'img/mercado/coca-lata.svg'),
    ('sem_alcool', 'Guaraná Antarctica lata', '350 ml', 4.9, 6, 920, 'img/mercado/guarana-lata.svg'),
    ('sem_alcool', 'Água tônica Schweppes lata', '350 ml', 5.5, 6, 930, 'img/mercado/tonica-lata.svg'),
    ('sem_alcool', 'Red Bull', 'lata 250 ml', 12.9, 4, 940, 'img/mercado/redbull-lata.svg'),
    ('sem_alcool', 'Red Bull Zero', 'lata 250 ml', 12.9, 4, 942, 'img/mercado/redbull-zero.svg'),
    ('sem_alcool', 'Red Bull Melancia', 'lata 250 ml', 12.9, 4, 944, 'img/mercado/redbull-melancia.svg'),
    ('sem_alcool', 'Red Bull Tropical', 'lata 250 ml', 12.9, 4, 946, 'img/mercado/redbull-tropical.svg'),
    ('carne', 'Picanha', '1 kg', 109, 1, 1010, 'img/mercado/picanha.svg'),
    ('carne', 'Fraldinha', '1 kg', 72, 1, 1020, 'img/mercado/fraldinha.svg'),
    ('carne', 'Linguiça toscana', '1 kg', 36, 1, 1030, 'img/mercado/linguica.svg'),
    ('carne', 'Coração de frango', '1 kg', 48, 1, 1040, 'img/mercado/coracao.svg'),
    ('carne', 'Pão de alho', 'pacote', 24, 1, 1050, 'img/mercado/pao-de-alho.svg'),
    ('petisco', 'Ruffles Original', 'pacote 115 g', 17.9, 1, 1100, 'img/mercado/ruffles.svg'),
    ('petisco', 'Doritos Queijo Nacho', 'pacote 140 g', 19.9, 1, 1102, 'img/mercado/doritos.svg'),
    ('petisco', 'Cheetos Assado', 'pacote 125 g', 14.9, 1, 1104, 'img/mercado/cheetos.svg'),
    ('petisco', 'Cebolitos', 'pacote 110 g', 12.9, 1, 1106, 'img/mercado/cebolitos.svg'),
    ('petisco', 'Fandangos Presunto', 'pacote 140 g', 14.9, 1, 1108, 'img/mercado/fandangos.svg'),
    ('petisco', 'Takis Fuego', 'pacote 100 g', 16.9, 1, 1110, 'img/mercado/takis-fuego.svg'),
    ('petisco', 'Takis Intense Nacho', 'pacote 100 g', 16.9, 1, 1111, 'img/mercado/takis-nacho.svg'),
    ('petisco', 'Lay''s Clássica', 'pacote 80 g', 14.9, 1, 1112, 'img/mercado/lays.svg'),
    ('petisco', 'Lay''s Sensações', 'pacote 80 g', 14.9, 1, 1114, 'img/mercado/lays-sensacoes.svg'),
    ('petisco', 'Stiksy', 'pacote 120 g', 10.9, 1, 1116, 'img/mercado/stiksy.svg'),
    ('petisco', 'Amendoim japonês', 'pacote 150 g', 10.9, 1, 1120, 'img/mercado/amendoim.svg'),
    ('petisco', 'Mix de castanhas', 'pacote 200 g', 29.9, 1, 1130, 'img/mercado/castanhas.svg')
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

-- mercados ainda escondidos (o Duo Market): aplica o catálogo inteiro (o preço ainda não foi revisado pelo mercado).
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
