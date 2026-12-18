-- publicar: auto
-- v13 (Rodrigo 18/12: "fotos de produtos reais"): todas as fotos viram foto real da embalagem (fabricante/loja), em img/mercado/<slug>.webp,
-- inclusive refrigerantes zero e 2 L, frutas e churrasco. Pacotes do churrasco com o peso da embalagem; peças com o peso médio (preços seguem provisórios). Resto igual ao v12. Idempotente.

alter table public.mercado_produtos drop constraint if exists mercado_produtos_categoria_check;
alter table public.mercado_produtos add constraint mercado_produtos_categoria_check check (categoria in
  ('cerveja', 'espumante', 'vinho_branco', 'vinho_rose', 'vinho', 'gin', 'vodka', 'whisky', 'cachaca', 'licor', 'destilado', 'sem_alcool', 'fruta', 'carne', 'petisco', 'outro'));

create or replace function public.mercado_grupo(categoria text)
returns text language sql immutable as $$
  select case
    when categoria = 'cerveja' then 'cerveja'
    when categoria in ('espumante', 'vinho_branco', 'vinho_rose', 'vinho') then 'vinho'
    when categoria in ('gin', 'vodka', 'whisky', 'cachaca', 'licor', 'destilado') then 'destilado'
    when categoria = 'sem_alcool' then 'sem_alcool'
    when categoria = 'carne' then 'carne'
    when categoria = 'fruta' then 'fruta'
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
                                               'sem_alcool', 'fruta', 'carne', 'petisco', 'outro') then raise exception 'CATEGORIA'; end if;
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

-- frutas (caipirinha): de 500 em 500 g; no total do pedido de 1 kg (até 4 pessoas) a 3 kg (12 ou mais)
create or replace function public.mercado_limite(grupo text, pessoas int)
returns int language sql immutable as $$
  select case grupo
    when 'cerveja' then least(144, greatest(24, 12 * p))
    when 'vinho' then least(12, greatest(3, p))
    when 'destilado' then least(6, greatest(2, ceil(p / 2.0)::int))
    when 'sem_alcool' then least(72, greatest(12, 6 * p))
    when 'carne' then least(8, greatest(2, ceil(p / 2.0)::int))
    when 'fruta' then least(6, greatest(2, ceil(p / 2.0)::int))
    else least(16, greatest(3, p)) end
  from (select greatest(2, coalesce(pessoas, 2)) p) x
$$;
grant execute on function public.mercado_limite(text, int) to anon, authenticated, service_role;

drop function if exists public._mercado_catalogo_padrao();
create function public._mercado_catalogo_padrao()
returns table (categoria text, nome text, detalhe text, neto numeric, pacote int, ordem int, foto text) language sql immutable as $$
  values
    ('cerveja', 'Corona long neck', '330 ml', 8.5, 6, 10, 'img/mercado/corona-ln.webp'),
    ('cerveja', 'Corona lata', '350 ml', 7.0, 6, 20, 'img/mercado/corona-lata.webp'),
    ('cerveja', 'Coronita', 'long neck 210 ml', 5.8, 6, 30, 'img/mercado/coronita.webp'),
    ('cerveja', 'Corona sem álcool long neck', '330 ml', 8.5, 6, 35, 'img/mercado/corona-cero.webp'),
    ('cerveja', 'Heineken long neck', '330 ml', 7.8, 6, 40, 'img/mercado/heineken-ln.webp'),
    ('cerveja', 'Heineken lata', '350 ml', 6.5, 6, 50, 'img/mercado/heineken-lata.webp'),
    ('cerveja', 'Heineken long neck pequena', '250 ml', 5.9, 6, 52, 'img/mercado/heineken-mini.webp'),
    ('cerveja', 'Heineken 0.0 long neck (sem álcool)', '330 ml', 7.8, 6, 55, 'img/mercado/heineken-zero.webp'),
    ('cerveja', 'Stella Artois Pure Gold long neck', '330 ml', 7.8, 6, 60, 'img/mercado/stella-ln.webp'),
    ('cerveja', 'Stella Artois Pure Gold lata', '350 ml', 6.5, 6, 70, 'img/mercado/stella-lata.webp'),
    ('cerveja', 'Stella Artois long neck', '330 ml', 7.0, 6, 72, 'img/mercado/stella-normal-ln.webp'),
    ('cerveja', 'Stella Artois lata', '350 ml', 5.9, 6, 74, 'img/mercado/stella-normal-lata.webp'),
    ('cerveja', 'Budweiser long neck', '330 ml', 6.5, 6, 76, 'img/mercado/budweiser-ln.webp'),
    ('cerveja', 'Budweiser lata', '350 ml', 5.7, 6, 78, 'img/mercado/budweiser-lata.webp'),
    ('cerveja', 'Red Stripe long neck', '355 ml', 8.9, 6, 79, 'img/mercado/red-stripe-ln.webp'),
    ('espumante', 'Chandon Réserve Brut', 'garrafa 750 ml', 129, 1, 210, 'img/mercado/chandon-brut.webp'),
    ('espumante', 'Chandon Brut Rosé', 'garrafa 750 ml', 139, 1, 220, 'img/mercado/chandon-rose.webp'),
    ('espumante', 'Bottega Gold', 'Prosecco DOC Brut · 750 ml', 299, 1, 230, 'img/mercado/bottega-gold.webp'),
    ('espumante', 'Bottega Rose Gold', 'espumante rosé Pinot Nero · 750 ml', 299, 1, 240, 'img/mercado/bottega-rose-gold.webp'),
    ('espumante', 'Bottega Millesimato Brut', 'Prosecco · 750 ml', 89, 1, 250, 'img/mercado/bottega-millesimato.webp'),
    ('espumante', 'Veuve du Vernay Brut', 'França · 750 ml', 59.9, 1, 260, 'img/mercado/veuve-brut.webp'),
    ('espumante', 'Veuve du Vernay Brut Rosé', 'França · 750 ml', 69.9, 1, 270, 'img/mercado/veuve-rose.webp'),
    ('espumante', 'Freixenet 0,0% (sem álcool)', 'Espanha · 750 ml', 82, 1, 280, 'img/mercado/freixenet-zero.webp'),
    ('espumante', 'Moët & Chandon Impérial Brut', 'Champagne, França · 750 ml', 590, 1, 282, 'img/mercado/moet-brut.webp'),
    ('espumante', 'Moët & Chandon Rosé Impérial', 'Champagne, França · 750 ml', 720, 1, 284, 'img/mercado/moet-rose.webp'),
    ('espumante', 'Veuve Clicquot Brut', 'Champagne, França · 750 ml', 650, 1, 286, 'img/mercado/clicquot-brut.webp'),
    ('vinho_branco', 'Norton Porteño Chardonnay', 'Argentina · 750 ml', 29.9, 1, 310, 'img/mercado/vb-porteno.webp'),
    ('vinho_branco', 'Alfredo Roca Alma Inquieta White Malbec', 'Argentina · 750 ml', 69, 1, 320, 'img/mercado/vb-alfredo-roca.webp'),
    ('vinho_branco', 'Corbelli Pinot Grigio', 'Itália · 750 ml', 79, 1, 330, 'img/mercado/vb-corbelli.webp'),
    ('vinho_branco', 'Patriarche Héritage Blanc', 'França · 750 ml', 79, 1, 340, 'img/mercado/vb-patriarche.webp'),
    ('vinho_branco', 'Moillard Chablis Coquillage', 'França · 750 ml', 369, 1, 350, 'img/mercado/vb-chablis.webp'),
    ('vinho_rose', 'Patriarche Héritage Rosé', 'França · 750 ml', 59.9, 1, 410, 'img/mercado/vr-patriarche.webp'),
    ('gin', 'Gin Beefeater', 'garrafa 750 ml', 129, 1, 510, 'img/mercado/gin-beefeater.webp'),
    ('gin', 'Gin Tanqueray', 'garrafa 750 ml', 155, 1, 520, 'img/mercado/gin-tanqueray.webp'),
    ('gin', 'Gin Bombay Sapphire', 'garrafa 750 ml', 155, 1, 530, 'img/mercado/gin-bombay.webp'),
    ('gin', 'Gin Gordon''s', 'garrafa 750 ml', 89, 1, 540, 'img/mercado/gin-gordons.webp'),
    ('vodka', 'Vodka Smirnoff', 'garrafa 998 ml', 48, 1, 610, 'img/mercado/vodka-smirnoff.webp'),
    ('vodka', 'Vodka Absolut', 'garrafa 1 L', 112, 1, 620, 'img/mercado/vodka-absolut.webp'),
    ('vodka', 'Vodka Cîroc', 'garrafa 750 ml', 259, 1, 630, 'img/mercado/vodka-ciroc.webp'),
    ('vodka', 'Vodka Belvedere', 'garrafa 700 ml', 235, 1, 640, 'img/mercado/vodka-belvedere.webp'),
    ('vodka', 'Vodka Grey Goose', 'garrafa 750 ml', 270, 1, 650, 'img/mercado/vodka-grey-goose.webp'),
    ('whisky', 'Johnnie Walker Red Label', 'garrafa 1 L', 118, 1, 710, 'img/mercado/whisky-red.webp'),
    ('whisky', 'Johnnie Walker Black Label', 'garrafa 1 L', 235, 1, 720, 'img/mercado/whisky-black.webp'),
    ('whisky', 'Johnnie Walker Gold Label Reserve', 'garrafa 750 ml', 330, 1, 725, 'img/mercado/whisky-gold.webp'),
    ('whisky', 'Chivas Regal 12 anos', 'garrafa 1 L', 225, 1, 730, 'img/mercado/whisky-chivas.webp'),
    ('whisky', 'Jack Daniel''s', 'garrafa 1 L', 189, 1, 740, 'img/mercado/whisky-jack.webp'),
    ('whisky', 'Ballantine''s Finest', 'garrafa 1 L', 99, 1, 750, 'img/mercado/whisky-ballantines.webp'),
    ('whisky', 'Ballantine''s 12 anos', 'garrafa 1 L', 199, 1, 760, 'img/mercado/whisky-ballantines12.webp'),
    ('whisky', 'Buchanan''s 12 anos', 'garrafa 1 L', 259, 1, 770, 'img/mercado/whisky-buchanans.webp'),
    ('whisky', 'The Macallan 12 anos Double Cask', 'garrafa 700 ml', 769, 1, 780, 'img/mercado/whisky-macallan.webp'),
    ('cachaca', 'Cachaça Sagatiba Pura', 'garrafa 700 ml', 53, 1, 790, 'img/mercado/cachaca-sagatiba.webp'),
    ('cachaca', 'Cachaça 51', 'garrafa 965 ml', 18, 1, 795, 'img/mercado/cachaca-51.webp'),
    ('licor', 'Licor 43', 'garrafa 700 ml', 177, 1, 800, 'img/mercado/licor-43.webp'),
    ('licor', 'Licor 43 Chocolate', 'garrafa 700 ml', 189, 1, 802, 'img/mercado/licor-43-chocolate.webp'),
    ('licor', 'Baileys', 'garrafa 750 ml', 142, 1, 804, 'img/mercado/licor-baileys.webp'),
    ('destilado', 'Aperol', 'garrafa 750 ml', 65, 1, 810, 'img/mercado/aperol.webp'),
    ('destilado', 'Rum Bacardi Carta Blanca', 'garrafa 980 ml', 53, 1, 820, 'img/mercado/rum-bacardi.webp'),
    ('sem_alcool', 'Coca-Cola lata', '350 ml', 5.5, 6, 910, 'img/mercado/coca-lata.webp'),
    ('sem_alcool', 'Coca-Cola Zero lata', '350 ml', 5.5, 6, 912, 'img/mercado/coca-zero-lata.webp'),
    ('sem_alcool', 'Guaraná Antarctica lata', '350 ml', 4.9, 6, 920, 'img/mercado/guarana-lata.webp'),
    ('sem_alcool', 'Guaraná Antarctica Zero lata', '350 ml', 4.9, 6, 922, 'img/mercado/guarana-zero-lata.webp'),
    ('sem_alcool', 'Coca-Cola 2 L', 'garrafa 2 litros', 14.9, 1, 924, 'img/mercado/coca-2l.webp'),
    ('sem_alcool', 'Coca-Cola Zero 2 L', 'garrafa 2 litros', 14.9, 1, 925, 'img/mercado/coca-zero-2l.webp'),
    ('sem_alcool', 'Guaraná Antarctica 2 L', 'garrafa 2 litros', 11.9, 1, 926, 'img/mercado/guarana-2l.webp'),
    ('sem_alcool', 'Guaraná Antarctica Zero 2 L', 'garrafa 2 litros', 11.9, 1, 927, 'img/mercado/guarana-zero-2l.webp'),
    ('sem_alcool', 'Água tônica Schweppes lata', '350 ml', 5.5, 6, 930, 'img/mercado/tonica-lata.webp'),
    ('sem_alcool', 'Red Bull', 'lata 250 ml', 12.9, 4, 940, 'img/mercado/redbull-lata.webp'),
    ('sem_alcool', 'Red Bull Zero', 'lata 250 ml', 12.9, 4, 942, 'img/mercado/redbull-zero.webp'),
    ('sem_alcool', 'Red Bull Melancia', 'lata 250 ml', 12.9, 4, 944, 'img/mercado/redbull-melancia.webp'),
    ('sem_alcool', 'Red Bull Tropical', 'lata 250 ml', 12.9, 4, 946, 'img/mercado/redbull-tropical.webp'),
    ('fruta', 'Limão taiti', '500 g', 4.5, 1, 960, 'img/mercado/limao.webp'),
    ('fruta', 'Maracujá', '500 g', 9.9, 1, 962, 'img/mercado/maracuja.webp'),
    ('fruta', 'Kiwi', '500 g', 17.9, 1, 964, 'img/mercado/kiwi.webp'),
    ('carne', 'Picanha Bassi', 'peça de cerca de 1,2 kg', 189, 1, 1010, 'img/mercado/picanha-bassi.webp'),
    ('carne', 'Picanha Maturatta', 'peça de cerca de 1,4 kg', 139, 1, 1012, 'img/mercado/picanha-maturatta.webp'),
    ('carne', 'Contrafilé Bassi', 'peça de cerca de 1,3 kg', 139, 1, 1014, 'img/mercado/contrafile-bassi.webp'),
    ('carne', 'Contrafilé Maturatta', 'peça de cerca de 1,5 kg', 109, 1, 1016, 'img/mercado/contrafile-maturatta.webp'),
    ('carne', 'Linguiça toscana Na Brasa', 'pacote 700 g', 29.9, 1, 1020, 'img/mercado/linguica-toscana-nabrasa.webp'),
    ('carne', 'Linguiça cuiabana Seara', 'pacote 500 g', 32.9, 1, 1022, 'img/mercado/linguica-cuiabana-seara.webp'),
    ('carne', 'Linguiça de costela Cara Preta', 'pacote 300 g', 39.9, 1, 1024, 'img/mercado/linguica-costela-carapreta.webp'),
    ('carne', 'Coxinha da asa temperada Na Brasa', 'pacote 800 g', 36.9, 1, 1030, 'img/mercado/coxinha-asa-nabrasa.webp'),
    ('carne', 'Coração de frango temperado Na Brasa', 'pacote', 44.9, 1, 1032, 'img/mercado/coracao-nabrasa.webp'),
    ('carne', 'Queijo coalho Crioulo no espeto', 'pacote com 7 espetos (cerca de 340 g)', 34.9, 1, 1040, 'img/mercado/queijo-coalho.webp'),
    ('carne', 'Pão de alho Santa Massa', 'pacote 400 g', 24.9, 1, 1050, 'img/mercado/pao-de-alho-santamassa.webp'),
    ('petisco', 'Ruffles Original', 'pacote 115 g', 17.9, 1, 1100, 'img/mercado/ruffles.webp'),
    ('petisco', 'Doritos Queijo Nacho', 'pacote 140 g', 19.9, 1, 1102, 'img/mercado/doritos.webp'),
    ('petisco', 'Cheetos Assado', 'pacote 125 g', 14.9, 1, 1104, 'img/mercado/cheetos.webp'),
    ('petisco', 'Cebolitos', 'pacote 110 g', 12.9, 1, 1106, 'img/mercado/cebolitos.webp'),
    ('petisco', 'Fandangos Presunto', 'pacote 140 g', 14.9, 1, 1108, 'img/mercado/fandangos.webp'),
    ('petisco', 'Takis Fuego', 'pacote 100 g', 16.9, 1, 1110, 'img/mercado/takis-fuego.webp'),
    ('petisco', 'Takis Intense Nacho', 'pacote 100 g', 16.9, 1, 1111, 'img/mercado/takis-nacho.webp'),
    ('petisco', 'Lay''s Clássica', 'pacote 80 g', 14.9, 1, 1112, 'img/mercado/lays.webp'),
    ('petisco', 'Lay''s Sensações', 'pacote 80 g', 14.9, 1, 1114, 'img/mercado/lays-sensacoes.webp'),
    ('petisco', 'Stiksy', 'pacote 120 g', 10.9, 1, 1116, 'img/mercado/stiksy.webp'),
    ('petisco', 'Amendoim japonês', 'pacote 150 g', 10.9, 1, 1120, 'img/mercado/amendoim.webp'),
    ('petisco', 'Mix de castanhas', 'pacote 200 g', 29.9, 1, 1130, 'img/mercado/castanhas.webp')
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
-- renomeia antes de sincronizar (a sincronização casa pelo nome)
update public.mercado_produtos set nome = 'Corona sem álcool long neck' where nome = 'Corona Cero long neck (sem álcool)';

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
