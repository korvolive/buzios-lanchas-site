-- publicar: auto
-- Rodrigo 25/12/2026 ("corrige"), depois de ligar o barman no site:
-- 1) O que a empresa de barman escreve (nome do drink, sabores e "o que vem no kit") aparecia em português nas páginas
--    em inglês e espanhol. Agora tem tradução guardada em textos_traduzidos (pt -> en/es). Os textos de hoje entram
--    revisados aqui; texto novo que a empresa salvar é traduzido sozinho pelo notificar (rodada "fim"), via
--    textos_barman_sem_traducao(). Sem tradução, a página mostra o português, como antes.
-- 2) A mensagem do chat "pague o sinal de R$ X" dizia só "o sinal" quando o valor também tinha barman, bebidas ou
--    kits de pesca. Agora cita tudo que está somado (jetski, fotógrafo, barman, bebidas, kits de pesca).
-- Idempotente.

create table if not exists public.textos_traduzidos (
  pt text primary key,
  en text,
  es text,
  auto boolean not null default false,
  em timestamptz not null default now()
);
alter table public.textos_traduzidos enable row level security; -- sem política: só funções do servidor leem e gravam
revoke all on table public.textos_traduzidos from public, anon, authenticated;
grant select, insert, update on table public.textos_traduzidos to service_role;

create or replace function public._tr(t text, l text)
returns text
language sql
stable
security definer
set search_path to 'public'
as $function$
  select case l when 'en' then x.en when 'es' then x.es end from public.textos_traduzidos x where x.pt = btrim(t)
$function$;
revoke all on function public._tr(text, text) from public, anon, authenticated;
grant execute on function public._tr(text, text) to service_role;

-- textos atuais da Cocktail & Dreams, revisados (não sobrescreve correção feita depois)
insert into public.textos_traduzidos (pt, en, es) values
  ('Moscow Mule', 'Moscow Mule', 'Moscow Mule'),
  ('Caipirinha', 'Caipirinha', 'Caipiriña'),
  ('Caipivodka', 'Caipivodka', 'Caipivodka'),
  ('Gin Tônica', 'Gin and Tonic', 'Gin Tonic'),
  ('Aperol Spritz', 'Aperol Spritz', 'Aperol Spritz'),
  ('Limão', 'Lime', 'Limón'),
  ('Maracujá', 'Passion fruit', 'Maracuyá'),
  ('Morango', 'Strawberry', 'Frutilla'),
  ('Kiwi', 'Kiwi', 'Kiwi'),
  ('Tradicional', 'Classic', 'Clásico'),
  ('Azedinho', 'Tangy', 'Ácido'),
  ('Frutas vermelhas', 'Berries', 'Frutos rojos'),
  ('1 garrafa de vodka (1 L), espuma de gengibre pronta, limão, açúcar e gelo',
   '1 bottle of vodka (1 L), ready-made ginger foam, lime, sugar and ice',
   '1 botella de vodka (1 L), espuma de jengibre lista, limón, azúcar y hielo'),
  ('1 garrafa de cachaça Sagatiba (1 L), a fruta do sabor escolhido, açúcar e gelo',
   '1 bottle of Sagatiba cachaça (1 L), the fruit of the chosen flavor, sugar and ice',
   '1 botella de cachaça Sagatiba (1 L), la fruta del sabor elegido, azúcar y hielo'),
  ('1 garrafa de vodka (1 L), a fruta do sabor escolhido, açúcar e gelo',
   '1 bottle of vodka (1 L), the fruit of the chosen flavor, sugar and ice',
   '1 botella de vodka (1 L), la fruta del sabor elegido, azúcar y hielo'),
  ('1 garrafa de gin (750 ml), água tônica, limão, especiarias e gelo',
   '1 bottle of gin (750 ml), tonic water, lime, spices and ice',
   '1 botella de gin (750 ml), agua tónica, limón, especias y hielo'),
  ('1 garrafa de Aperol (750 ml), 2 espumante, água com gás, laranja e gelo',
   '1 bottle of Aperol (750 ml), 2 bottles of sparkling wine, soda water, orange and ice',
   '1 botella de Aperol (750 ml), 2 botellas de espumante, agua con gas, naranja y hielo')
on conflict (pt) do nothing;

-- textos de barman ainda sem tradução (o notificar traduz e grava; só o servidor)
create or replace function public.textos_barman_sem_traducao()
returns setof text
language sql
stable
security definer
set search_path to 'public'
as $function$
  select distinct t from (
    select btrim(k.nome) t from public.barman_kits k where k.ativo
    union all select btrim(k.incluso) from public.barman_kits k where k.ativo
    union all select btrim(i.sabor) from public.barman_bebidas i where i.ativo
  ) z
  where coalesce(t, '') <> '' and not exists (select 1 from public.textos_traduzidos x where x.pt = z.t and x.en is not null and x.es is not null)
  limit 30
$function$;
revoke all on function public.textos_barman_sem_traducao() from public, anon, authenticated;
grant execute on function public.textos_barman_sem_traducao() to service_role;

-- site: mesmos campos de antes + as traduções (kit_nome_en/es, kit_incluso_en/es, sabor_en/es)
create or replace function public.barmans_site(p_data date default null::date, p_lancha text default null::text)
returns jsonb
language sql
stable
security definer
set search_path to 'public'
as $function$
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', b.id, 'nome', b.nome, 'foto', b.foto, 'fotos', b.fotos, 'bio', b.bio, 'instagram', b.instagram,
      'valor', public.barman_valor(b.diaria, b.comissao_pct), 'valor4', public.barman_valor(b.diaria_4h, b.comissao_pct),
      'livre', p_data is null or public.barman_livre(b.id, p_data) is not null,
      'itens', coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'nome', i.nome, 'detalhe', i.detalhe, 'valor', public.barman_valor(i.neto, b.comissao_pct),
                                                             'valor_mais', public.barman_valor(public._barman_neto_mais(i.neto, k.desc_mais), b.comissao_pct),
                                                             'sabor', i.sabor, 'marca', i.marca, 'rende', k.rende, 'lim', b.drinks_pessoa, 'kit', k.id, 'kit_nome', k.nome, 'kit_incluso', k.incluso,
                                                             'kit_nome_en', public._tr(k.nome, 'en'), 'kit_nome_es', public._tr(k.nome, 'es'),
                                                             'kit_incluso_en', public._tr(k.incluso, 'en'), 'kit_incluso_es', public._tr(k.incluso, 'es'),
                                                             'sabor_en', public._tr(i.sabor, 'en'), 'sabor_es', public._tr(i.sabor, 'es'))
                                 order by k.ordem, k.id, i.ordem, i.id)
                           from public.barman_bebidas i join public.barman_kits k on k.id = i.kit and k.barman = b.id and k.ativo and k.no_site
                          where i.barman = b.id and i.ativo), '[]'::jsonb))
    order by public.barman_valor(b.diaria, b.comissao_pct), b.nome), '[]'::jsonb)
  from public.barmans b
  where b.ativo and not b.oculto and b.diaria is not null and b.foto is not null
    and (p_lancha is null or public.barman_lancha_ok(p_lancha))
$function$;
grant execute on function public.barmans_site(date, text) to anon, authenticated, service_role;

-- "o sinal da lancha com o jetski, o barman e as bebidas"
create or replace function public._sinal_com(j numeric, f numeric, b numeric, m numeric, k numeric)
returns text
language sql
immutable
set search_path to 'public'
as $function$
  select case when cardinality(a) = 0 then 'o sinal'
              when cardinality(a) = 1 then 'o sinal da lancha com ' || a[1]
              else 'o sinal da lancha com ' || array_to_string(a[1:cardinality(a) - 1], ', ') || ' e ' || a[cardinality(a)] end
  from (select array_remove(array[
          case when coalesce(j, 0) > 0 then 'o jetski' end,
          case when coalesce(f, 0) > 0 then 'o fotógrafo' end,
          case when coalesce(b, 0) > 0 then 'o barman' end,
          case when coalesce(m, 0) > 0 then 'as bebidas' end,
          case when coalesce(k, 0) > 0 then 'os kits de pesca' end], null) a) z
$function$;
grant execute on function public._sinal_com(numeric, numeric, numeric, numeric, numeric) to service_role;

-- troca o "case" antigo (só jetski/fotógrafo) nas 3 funções que escrevem a mensagem do sinal; o resto do corpo fica igual
do $$
declare f regprocedure; d text; n text;
begin
  foreach f in array array['public.mb_libera_sinal_sozinho()'::regprocedure, 'public.liberar_sinal(bigint,numeric)'::regprocedure, 'public.dono_aprovar(uuid)'::regprocedure] loop
    d := pg_get_functiondef(f);
    if position('_sinal_com(' in d) > 0 then continue; end if; -- já trocada
    n := regexp_replace(d,
      'case when coalesce\((p|new)\.jetski_valor, 0\) > 0 and coalesce\(\1\.fotografo_valor, 0\) > 0 then ''o sinal da lancha com o jetski e o fotógrafo'' when coalesce\(\1\.jetski_valor, 0\) > 0 then ''o sinal da lancha com o jetski'' when coalesce\(\1\.fotografo_valor, 0\) > 0 then ''o sinal da lancha com o fotógrafo'' else ''o sinal'' end',
      'public._sinal_com(\1.jetski_valor, \1.fotografo_valor, \1.barman_valor, \1.mercado_valor, \1.pesca_valor)', 'g');
    if n = d then raise exception 'texto do sinal não encontrado em %', f; end if;
    execute n;
  end loop;
end $$;
