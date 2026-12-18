-- publicar: auto
-- Bebidas e comidas entregues na lancha (Rodrigo 2026-12-18, conversa "Vender bebidas e comidas do Duo Market no passeio").
-- Primeiro fornecedor: Duo Market (Thiago Pires, parceiro THIAGO69): mercado, padaria e restaurante.
-- * O cliente escolhe na página da lancha (ou na página de pagamento) as bebidas, carnes e petiscos do catálogo do mercado.
--   O mercado entrega direto na lancha, antes do embarque.
-- * Só aparece se o passeio começar daqui a pelo menos 4 HORAS (antecedencia_h do mercado; o administrador pode passar por cima).
-- * Cerveja e itens de pacote vão de 6 em 6 (6, 12, 18, 24...): coluna "pacote" do produto; o banco recusa quantidade fora do pacote.
-- * Pedido mínimo de R$ 200 (valor que o cliente paga; coluna "minimo" do mercado).
-- * Preço do catálogo = LÍQUIDO do mercado (preço especial do Thiago). A comissão da Búzios vai por cima (padrão 15%, só o
--   administrador muda), arredondada para cima (R$ 0,10 abaixo de R$ 20; R$ 1 acima). O cliente vê só o preço final.
-- * Pago online junto com o sinal da lancha (igual ao barman e ao fotógrafo). O mercado marca "Entregue" no painel e recebe o
--   líquido pelo Asaas depois do passeio (só depois de marcado como entregue).
-- * Não ocupa lugar na lancha. Grupo de várias lanchas: não (igual ao barman).
-- * Fica escondido (oculto) até o administrador mostrar no site.
-- Idempotente.

-- ===== tabelas =====
create table if not exists public.mercados (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null unique references auth.users(id) on delete cascade,
  nome text not null check (char_length(nome) between 1 and 60),
  foto text check (foto is null or char_length(foto) <= 400),
  bio text check (bio is null or char_length(bio) <= 500),
  instagram text check (instagram is null or instagram ~ '^[A-Za-z0-9._]{1,30}$'),
  whatsapp text check (whatsapp is null or char_length(whatsapp) <= 30),
  comissao_pct int not null default 15 check (comissao_pct between 0 and 40),
  minimo numeric not null default 200 check (minimo between 0 and 5000),
  antecedencia_h int not null default 4 check (antecedencia_h between 1 and 72),
  ativo boolean not null default true,
  oculto boolean not null default true,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);
alter table public.mercados enable row level security;

-- catálogo: preço = líquido do mercado por UNIDADE; pacote = de quanto em quanto o cliente pede (cerveja 6)
create table if not exists public.mercado_produtos (
  id bigint generated always as identity primary key,
  mercado uuid not null references public.mercados(id) on delete cascade,
  categoria text not null check (categoria in ('cerveja', 'gin', 'vodka', 'whisky', 'destilado', 'espumante', 'vinho', 'sem_alcool', 'carne', 'petisco', 'outro')),
  nome text not null check (char_length(btrim(nome)) between 2 and 60),
  detalhe text check (detalhe is null or char_length(detalhe) <= 60),
  neto numeric not null check (neto >= 0.5 and neto <= 5000),
  pacote int not null default 1 check (pacote between 1 and 48),
  ordem int not null default 0,
  ativo boolean not null default true,
  criado_em timestamptz not null default now()
);
create index if not exists mercado_produtos_mercado on public.mercado_produtos (mercado) where ativo;
alter table public.mercado_produtos enable row level security;

-- dias sem entrega (o mercado fecha; o cliente não vê o mercado nesse dia)
create table if not exists public.mercado_fechados (
  mercado uuid not null references public.mercados(id) on delete cascade,
  data date not null,
  criado_por uuid default auth.uid(),
  criado_em timestamptz not null default now(),
  primary key (mercado, data)
);
alter table public.mercado_fechados enable row level security;

alter table public.pedidos add column if not exists mercado uuid references public.mercados(id);
alter table public.pedidos add column if not exists mercado_itens jsonb;          -- [{id, categoria, nome, detalhe, qtd, neto, valor}] (o banco preenche)
alter table public.pedidos add column if not exists mercado_valor numeric;        -- o que o cliente paga (com a comissão)
alter table public.pedidos add column if not exists mercado_neto numeric;         -- o que o mercado recebe
alter table public.pedidos add column if not exists mercado_pct int;              -- comissão da Búzios no momento do pedido
alter table public.pedidos add column if not exists mercado_entregue_em timestamptz;
alter table public.pedidos add column if not exists mercado_entregue_por uuid;
alter table public.pedidos add column if not exists mercado_repasse text;         -- 'asaas:<id>' (ou 'asaas:enviando')
alter table public.pedidos add column if not exists mercado_repasse_em timestamptz;
create index if not exists pedidos_mercado on public.pedidos (mercado) where mercado is not null;
-- o cliente manda só o mercado e os itens com quantidade; valor e líquido o banco calcula
grant insert (mercado, mercado_itens) on public.pedidos to authenticated;

revoke all on public.mercados, public.mercado_produtos, public.mercado_fechados from anon, authenticated;

-- ===== regras =====
-- preço do cliente por unidade: líquido + comissão, arredondado para cima (R$ 0,10 até R$ 20; R$ 1 acima)
create or replace function public.mercado_preco(neto numeric, pct int)
returns numeric language sql immutable set search_path to 'public' as $$
  select case when neto is null or neto <= 0 then null
    when neto * (100 + greatest(least(coalesce(pct, 15), 40), 0)) / 100.0 < 20
      then round(ceil(round(neto * (100 + greatest(least(coalesce(pct, 15), 40), 0)) / 100.0, 4) * 10) / 10.0, 2)
    else round(ceil(round(neto * (100 + greatest(least(coalesce(pct, 15), 40), 0)) / 100.0, 4)), 2) end
$$;
grant execute on function public.mercado_preco(numeric, int) to anon, authenticated;

create or replace function public.pode_mercado(m uuid)
returns boolean language sql stable security definer set search_path to 'public' as $$
  select public.e_admin() or exists (select 1 from public.mercados x where x.id = m and x.user_id = auth.uid())
$$;
revoke all on function public.pode_mercado(uuid) from public, anon;
grant execute on function public.pode_mercado(uuid) to authenticated;

create or replace function public._mercado_meu() returns uuid
language sql stable security definer set search_path to 'public' as $$
  select id from public.mercados where user_id = auth.uid() limit 1
$$;
revoke all on function public._mercado_meu() from public, anon, authenticated;

-- início do passeio (horário de Brasília): hora marcada ou padrão do período (manhã/dia 10h, tarde 14h, noite 18h)
create or replace function public.passeio_inicio(d date, horario text, hora_ini text)
returns timestamptz language sql stable set search_path to 'public' as $$
  select case when d is null then null else
    ((d + coalesce(case when hora_ini ~ '^\d{1,2}:\d{2}' then hora_ini::time end,
       case horario when 'tarde' then time '14:00' when 'noite' then time '18:00' else time '10:00' end)) at time zone 'America/Sao_Paulo') end
$$;
grant execute on function public.passeio_inicio(date, text, text) to anon, authenticated;

-- passou do prazo para o mercado entregar (padrão 4 h antes do início)
create or replace function public.mercado_tarde(m uuid, d date, horario text, hora_ini text)
returns boolean language sql stable security definer set search_path to 'public' as $$
  select d is null or now() > public.passeio_inicio(d, horario, hora_ini)
           - make_interval(hours => coalesce((select antecedencia_h from public.mercados where id = m), 4))
$$;
grant execute on function public.mercado_tarde(uuid, date, text, text) to anon, authenticated, service_role;

-- confere e põe o valor (da tela vem só o mercado e os itens com quantidade); a tela não muda depois de pedir
create or replace function public.tg_pedido_mercado()
returns trigger language plpgsql security definer set search_path to 'public' as $$
declare m public.mercados; tela boolean := auth.uid() is not null and not public.e_admin(); adm boolean := public.e_admin();
  it jsonb; pr public.mercado_produtos; q int; vi numeric := 0; ni numeric := 0; itens jsonb := '[]'::jsonb; vistos bigint[] := '{}'; un numeric;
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
  -- itens do catálogo: só do mercado escolhido, ativos, na conta do pacote (cerveja de 6 em 6), sem repetir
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
    un := public.mercado_preco(pr.neto, m.comissao_pct);
    itens := itens || jsonb_build_array(jsonb_build_object('id', pr.id, 'categoria', pr.categoria, 'nome', pr.nome, 'detalhe', pr.detalhe, 'qtd', q,
                                                           'pacote', pr.pacote, 'neto', pr.neto, 'valor', un));
    ni := ni + q * pr.neto; vi := vi + q * un;
  end loop;
  if not adm and vi < m.minimo then raise exception 'MERCADO_MINIMO'; end if;
  if vi > 20000 then raise exception 'MERCADO_ITENS'; end if;
  new.mercado_itens := itens; new.mercado_pct := m.comissao_pct;
  new.mercado_neto := round(ni, 2); new.mercado_valor := round(vi, 2);
  return new;
end $$;
revoke all on function public.tg_pedido_mercado() from public, anon, authenticated;
drop trigger if exists pedido_mercado on public.pedidos;
create trigger pedido_mercado before insert or update on public.pedidos
  for each row execute function public.tg_pedido_mercado();

-- ===== site: mercados à venda com o catálogo (sem WhatsApp nem conta). p_data: tira o mercado fechado nesse dia =====
create or replace function public.mercados_site(p_data date default null)
returns jsonb language sql stable security definer set search_path to 'public' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', m.id, 'nome', m.nome, 'foto', m.foto, 'bio', m.bio, 'instagram', m.instagram,
      'minimo', m.minimo, 'antecedencia_h', m.antecedencia_h,
      'itens', coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'categoria', i.categoria, 'nome', i.nome, 'detalhe', i.detalhe,
                                                             'pacote', i.pacote, 'valor', public.mercado_preco(i.neto, m.comissao_pct))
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

-- ===== administrador =====
-- catálogo inicial (Rodrigo 2026-12-18: gin Beefeater/Tanqueray/Bombay/Gordon's; vodka Smirnoff/Absolut/Cîroc/Belvedere/Grey Goose;
-- whisky; cerveja de 6 em 6; carnes e petiscos). Preços = estimativa do líquido; o Thiago ajusta no painel antes de ir para o site.
create or replace function public._mercado_catalogo_inicial(m uuid)
returns void language plpgsql security definer set search_path to 'public' as $$
begin
  if exists (select 1 from public.mercado_produtos where mercado = m) then return; end if;
  insert into public.mercado_produtos (mercado, categoria, nome, detalhe, neto, pacote, ordem) values
    (m, 'cerveja', 'Heineken long neck', '330 ml', 7, 6, 10),
    (m, 'cerveja', 'Stella Artois long neck', '330 ml', 6.5, 6, 20),
    (m, 'cerveja', 'Corona long neck', '330 ml', 7.5, 6, 30),
    (m, 'cerveja', 'Spaten lata', '350 ml', 4.5, 6, 40),
    (m, 'cerveja', 'Heineken 0.0 long neck', '330 ml', 7, 6, 50),
    (m, 'gin', 'Gin Beefeater', 'garrafa 750 ml', 110, 1, 110),
    (m, 'gin', 'Gin Tanqueray', 'garrafa 750 ml', 135, 1, 120),
    (m, 'gin', 'Gin Bombay Sapphire', 'garrafa 750 ml', 130, 1, 130),
    (m, 'gin', 'Gin Gordon''s', 'garrafa 750 ml', 85, 1, 140),
    (m, 'vodka', 'Vodka Smirnoff', 'garrafa 998 ml', 45, 1, 210),
    (m, 'vodka', 'Vodka Absolut', 'garrafa 1 L', 95, 1, 220),
    (m, 'vodka', 'Vodka Cîroc', 'garrafa 750 ml', 210, 1, 230),
    (m, 'vodka', 'Vodka Belvedere', 'garrafa 700 ml', 220, 1, 240),
    (m, 'vodka', 'Vodka Grey Goose', 'garrafa 750 ml', 230, 1, 250),
    (m, 'whisky', 'Johnnie Walker Red Label', 'garrafa 1 L', 110, 1, 310),
    (m, 'whisky', 'Johnnie Walker Black Label', 'garrafa 1 L', 210, 1, 320),
    (m, 'whisky', 'Chivas Regal 12 anos', 'garrafa 1 L', 200, 1, 330),
    (m, 'whisky', 'Jack Daniel''s', 'garrafa 1 L', 170, 1, 340),
    (m, 'espumante', 'Chandon Brut', 'garrafa 750 ml', 110, 1, 410),
    (m, 'destilado', 'Aperol', 'garrafa 750 ml', 55, 1, 510),
    (m, 'destilado', 'Rum Bacardi Carta Blanca', 'garrafa 980 ml', 55, 1, 520),
    (m, 'sem_alcool', 'Coca-Cola lata', '350 ml', 4, 6, 610),
    (m, 'sem_alcool', 'Guaraná Antarctica lata', '350 ml', 3.5, 6, 620),
    (m, 'sem_alcool', 'Água tônica Schweppes lata', '350 ml', 4, 6, 630),
    (m, 'sem_alcool', 'Red Bull lata', '250 ml', 9, 4, 640),
    (m, 'carne', 'Picanha', '1 kg', 90, 1, 710),
    (m, 'carne', 'Fraldinha', '1 kg', 60, 1, 720),
    (m, 'carne', 'Linguiça toscana', '1 kg', 30, 1, 730),
    (m, 'carne', 'Coração de frango', '1 kg', 35, 1, 740),
    (m, 'carne', 'Pão de alho', 'pacote', 18, 1, 750),
    (m, 'petisco', 'Batata chips', 'pacote 100 g', 12, 1, 810),
    (m, 'petisco', 'Amendoim japonês', 'pacote 150 g', 9, 1, 820),
    (m, 'petisco', 'Mix de castanhas', 'pacote 200 g', 25, 1, 830);
end $$;
revoke all on function public._mercado_catalogo_inicial(uuid) from public, anon, authenticated;

-- dar o papel de mercado a uma conta: catálogo inicial; continua escondido no site
create or replace function public.mercado_tornar(p_uid uuid)
returns uuid language plpgsql security definer set search_path to 'public', 'auth' as $$
declare v uuid; nm text;
begin
  if not public.e_admin() then raise exception 'SO_ADMIN'; end if;
  if not exists (select 1 from auth.users where id = p_uid) then raise exception 'SEM_CONTA'; end if;
  select id into v from public.mercados where user_id = p_uid;
  if v is not null then update public.mercados set ativo = true, atualizado_em = now() where id = v; perform public._mercado_catalogo_inicial(v); return v; end if;
  select coalesce(nullif(btrim(e.empresa), ''), nullif(btrim(c.nome), ''), nullif(btrim(x.raw_user_meta_data->>'full_name'), ''))
    into nm from auth.users x left join public.clientes c on c.user_id = x.id left join public.vendedores e on e.user_id = x.id where x.id = p_uid;
  insert into public.mercados (user_id, nome) values (p_uid, left(coalesce(nm, 'Mercado'), 60)) returning id into v;
  perform public._mercado_catalogo_inicial(v);
  return v;
end $$;
revoke all on function public.mercado_tornar(uuid) from public, anon;
grant execute on function public.mercado_tornar(uuid) to authenticated;

create or replace function public.mercado_remover(p_uid uuid)
returns boolean language plpgsql security definer set search_path to 'public' as $$
begin
  if not public.e_admin() then raise exception 'SO_ADMIN'; end if;
  update public.mercados set ativo = false, oculto = true, atualizado_em = now() where user_id = p_uid;
  return found;
end $$;
revoke all on function public.mercado_remover(uuid) from public, anon;
grant execute on function public.mercado_remover(uuid) to authenticated;

create or replace function public.mercados_admin()
returns table (id uuid, user_id uuid, nome text, foto text, comissao_pct int, minimo numeric, antecedencia_h int, ativo boolean, oculto boolean,
               conta_ok boolean, a_entregar int, itens int)
language sql stable security definer set search_path to 'public' as $$
  select m.id, m.user_id, m.nome, m.foto, m.comissao_pct, m.minimo, m.antecedencia_h, m.ativo, m.oculto,
         exists (select 1 from public.asaas_contas c where c.user_id = m.user_id and c.aprovada_em is not null),
         (select count(*)::int from public.pedidos p where p.mercado = m.id and p.status = 'aprovado' and p.bloqueio_id is not null
            and p.mercado_entregue_em is null and p.data >= (now() at time zone 'America/Sao_Paulo')::date),
         (select count(*)::int from public.mercado_produtos i where i.mercado = m.id and i.ativo)
  from public.mercados m where public.e_admin() order by m.ativo desc, m.nome
$$;
revoke all on function public.mercados_admin() from public, anon;
grant execute on function public.mercados_admin() to authenticated;

-- ===== o próprio mercado (ou o administrador) =====
create or replace function public.mercado_meu(p_mercado uuid default null)
returns jsonb language sql stable security definer set search_path to 'public' as $$
  select to_jsonb(m) - 'user_id' from public.mercados m
   where m.id = coalesce(p_mercado, public._mercado_meu()) and public.pode_mercado(m.id)
$$;
revoke all on function public.mercado_meu(uuid) from public, anon;
grant execute on function public.mercado_meu(uuid) to authenticated;

create or replace function public.mercado_salvar(p jsonb)
returns uuid language plpgsql security definer set search_path to 'public' as $$
declare v_id uuid := nullif(p->>'id', '')::uuid; v public.mercados; adm boolean := public.e_admin(); n int; d numeric;
begin
  if auth.uid() is null then raise exception 'SEM_LOGIN'; end if;
  if v_id is null then v_id := public._mercado_meu(); end if;
  if v_id is null or not public.pode_mercado(v_id) then raise exception 'SEM_PERMISSAO'; end if;
  select * into v from public.mercados where id = v_id for update;
  if p ? 'nome' then v.nome := left(coalesce(nullif(btrim(p->>'nome'), ''), v.nome), 60); end if;
  if p ? 'bio' then v.bio := nullif(left(btrim(coalesce(p->>'bio', '')), 500), ''); end if;
  if p ? 'whatsapp' then v.whatsapp := nullif(left(btrim(coalesce(p->>'whatsapp', '')), 30), ''); end if;
  if p ? 'instagram' then
    v.instagram := nullif(regexp_replace(btrim(coalesce(p->>'instagram', '')), '^@|^https?://(www\.)?instagram\.com/|/$', '', 'g'), '');
    if v.instagram is not null and v.instagram !~ '^[A-Za-z0-9._]{1,30}$' then raise exception 'INSTAGRAM'; end if;
  end if;
  if p ? 'foto' then
    v.foto := nullif(p->>'foto', '');
    if v.foto is not null and v.foto !~ ('^https://sqoperylsqcbcjpcrlnp\.supabase\.co/storage/v1/object/public/lanchas/mercado-' || v_id::text || '/[A-Za-z0-9._-]+$')
       and v.foto !~ '^https://www\.lanchaembuzios\.com\.br/img/parceiros/[a-z0-9_-]+\.png$' then raise exception 'FOTOS'; end if;
  end if;
  if adm and p ? 'comissao_pct' then
    n := nullif(p->>'comissao_pct', '')::int;
    if n is null or n < 0 or n > 40 then raise exception 'COMISSAO'; end if;
    v.comissao_pct := n;
  end if;
  if adm and p ? 'minimo' then
    d := nullif(p->>'minimo', '')::numeric;
    if d is null or d < 0 or d > 5000 then raise exception 'MINIMO'; end if;
    v.minimo := round(d);
  end if;
  if adm and p ? 'antecedencia_h' then
    n := nullif(p->>'antecedencia_h', '')::int;
    if n is null or n < 1 or n > 72 then raise exception 'ANTECEDENCIA'; end if;
    v.antecedencia_h := n;
  end if;
  if adm and p ? 'oculto' then v.oculto := coalesce((p->>'oculto')::boolean, true); end if;
  if adm and p ? 'ativo' then v.ativo := coalesce((p->>'ativo')::boolean, true); end if;
  if not v.oculto and v.foto is null then raise exception 'SEM_FOTO'; end if;
  if not v.oculto and v.whatsapp is null then raise exception 'SEM_WHATSAPP'; end if;
  update public.mercados set nome = v.nome, bio = v.bio, whatsapp = v.whatsapp, instagram = v.instagram, foto = v.foto,
    comissao_pct = v.comissao_pct, minimo = v.minimo, antecedencia_h = v.antecedencia_h, oculto = v.oculto, ativo = v.ativo, atualizado_em = now()
   where id = v_id;
  return v_id;
end $$;
revoke all on function public.mercado_salvar(jsonb) from public, anon;
grant execute on function public.mercado_salvar(jsonb) to authenticated;

-- catálogo: o mercado vê o líquido dele; o administrador vê também o preço do cliente
create or replace function public.mercado_produtos_meus(p_mercado uuid default null)
returns table (id bigint, categoria text, nome text, detalhe text, neto numeric, pacote int, valor numeric, ativo boolean, ordem int)
language sql stable security definer set search_path to 'public' as $$
  select i.id, i.categoria, i.nome, i.detalhe, i.neto, i.pacote, case when public.e_admin() then public.mercado_preco(i.neto, m.comissao_pct) end, i.ativo, i.ordem
    from public.mercado_produtos i join public.mercados m on m.id = i.mercado
   where i.mercado = coalesce(p_mercado, public._mercado_meu()) and public.pode_mercado(i.mercado)
   order by i.ativo desc, i.ordem, i.nome
$$;
revoke all on function public.mercado_produtos_meus(uuid) from public, anon;
grant execute on function public.mercado_produtos_meus(uuid) to authenticated;

-- cria (p_id null), edita ou tira do catálogo (p_ativo false). Pedidos já feitos guardam o preço da hora
create or replace function public.mercado_produto_salvar(p_id bigint, p_categoria text, p_nome text, p_detalhe text, p_neto numeric, p_pacote int,
                                                         p_ativo boolean default true, p_mercado uuid default null)
returns bigint language plpgsql security definer set search_path to 'public' as $$
declare m uuid := coalesce(p_mercado, public._mercado_meu()); v_id bigint;
begin
  if m is null or not public.pode_mercado(m) then raise exception 'SEM_PERMISSAO'; end if;
  if p_id is not null and not exists (select 1 from public.mercado_produtos where id = p_id and mercado = m) then raise exception 'NAO_E_SEU'; end if;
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

-- dias sem entrega: fechar/abrir (dia com entrega paga marcada não fecha)
create or replace function public.mercado_fechar(p_data date, p_fechar boolean, p_mercado uuid default null)
returns boolean language plpgsql security definer set search_path to 'public' as $$
declare m uuid := coalesce(p_mercado, public._mercado_meu()); hoje date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  if auth.uid() is null then raise exception 'SEM_LOGIN'; end if;
  if m is null or not public.pode_mercado(m) then raise exception 'SEM_PERMISSAO'; end if;
  if p_data is null or p_data < hoje or p_data > hoje + interval '2 years' then raise exception 'DATA'; end if;
  if p_fechar then
    if exists (select 1 from public.pedidos p where p.mercado = m and p.data = p_data and p.status = 'aprovado' and p.bloqueio_id is not null) then raise exception 'TEM_ENTREGA'; end if;
    insert into public.mercado_fechados (mercado, data) values (m, p_data) on conflict do nothing;
  else
    delete from public.mercado_fechados where mercado = m and data = p_data;
  end if;
  return true;
end $$;
revoke all on function public.mercado_fechar(date, boolean, uuid) from public, anon;
grant execute on function public.mercado_fechar(date, boolean, uuid) to authenticated;

create or replace function public.mercado_fechados_meus(p_mercado uuid default null)
returns setof date language sql stable security definer set search_path to 'public' as $$
  select f.data from public.mercado_fechados f
   where f.mercado = coalesce(p_mercado, public._mercado_meu()) and public.pode_mercado(f.mercado)
     and f.data >= (now() at time zone 'America/Sao_Paulo')::date order by f.data
$$;
revoke all on function public.mercado_fechados_meus(uuid) from public, anon;
grant execute on function public.mercado_fechados_meus(uuid) to authenticated;

-- entregas do mercado: pendentes (pagas), aguardando pagamento e histórico (90 dias). Nome e WhatsApp do cliente e do marinheiro
-- só depois do sinal pago. Só o que o mercado recebe (sem o preço do cliente).
create or replace function public.mercado_entregas(p_mercado uuid default null)
returns table (pedido bigint, data date, lancha text, horario text, hora_ini text, hora_fim text, inicio timestamptz, embarque text,
               pessoas int, pago boolean, cliente text, whatsapp text, marinheiro text, marinheiro_wa text,
               neto numeric, itens jsonb, entregue_em timestamptz, repasse text, cancelado boolean)
language plpgsql stable security definer set search_path to 'public' as $$
declare m uuid := coalesce(p_mercado, public._mercado_meu());
begin
  if m is null or not public.pode_mercado(m) then return; end if;
  return query
  select p.id, p.data, l.nome, p.horario,
         coalesce(an.hora_ini, p.hora_ini)::text, coalesce(an.hora_fim, p.hora_fim)::text,
         public.passeio_inicio(p.data, p.horario, coalesce(an.hora_ini, p.hora_ini)::text),
         coalesce(an.embarque, p.embarque), coalesce(an.pessoas, p.pessoas)::int, ok,
         case when ok then coalesce(nullif(btrim(an.cliente), ''), c.nome) end,
         case when ok then coalesce(nullif(btrim(an.telefone), ''), c.whatsapp) end,
         case when ok then coalesce(quem.nome, fr.nome, fx.nome) end,
         case when ok then coalesce(quem.telefone, fr.telefone, fx.telefone) end,
         p.mercado_neto,
         (select coalesce(jsonb_agg(x - 'valor'), '[]'::jsonb) from jsonb_array_elements(coalesce(p.mercado_itens, '[]'::jsonb)) x),
         p.mercado_entregue_em, p.mercado_repasse,
         not ok and not (p.status = 'pendente' and (p.prazo_vencido_em is null or p.comprovante_em is not null))
    from public.pedidos p
    cross join lateral (select p.status = 'aprovado' and p.bloqueio_id is not null and coalesce(p.motivo, '') <> 'credito' as ok) o
    left join public.lanchas l on l.slug = p.lancha
    left join public.anotacoes an on an.bloqueio_id = p.bloqueio_id
    left join public.clientes c on c.user_id = p.cliente
    left join public.marinheiros quem on quem.lancha = p.lancha and quem.user_id = an.marinheiro
    left join public.freelancers fr on fr.user_id = an.marinheiro
    left join lateral (select x.nome, x.telefone from public.marinheiros x where x.lancha = p.lancha and x.fixo order by x.nome limit 1) fx on true
   where p.mercado = m and p.data >= (now() at time zone 'America/Sao_Paulo')::date - 90
     and (p.status in ('aprovado', 'pendente'))
   order by p.data, 7;
end $$;
revoke all on function public.mercado_entregas(uuid) from public, anon;
grant execute on function public.mercado_entregas(uuid) to authenticated;

-- marcar entregue (ou desfazer, antes do repasse). Só pedido pago; a partir de 1 dia antes do passeio
create or replace function public.mercado_entregue(p_pedido bigint, p_entregue boolean)
returns timestamptz language plpgsql security definer set search_path to 'public' as $$
declare p public.pedidos;
begin
  if auth.uid() is null then raise exception 'SEM_LOGIN'; end if;
  select * into p from public.pedidos where id = p_pedido for update;
  if p.id is null or p.mercado is null then raise exception 'PEDIDO'; end if;
  if not public.pode_mercado(p.mercado) then raise exception 'NAO_E_SEU'; end if;
  if p.status <> 'aprovado' or p.bloqueio_id is null then raise exception 'NAO_PAGO'; end if;
  if p.mercado_repasse is not null then raise exception 'JA_PAGO'; end if;
  if p_entregue and p.data > (now() at time zone 'America/Sao_Paulo')::date + 1 then raise exception 'CEDO'; end if;
  perform set_config('app.mercado_ok', '1', true);
  update public.pedidos set mercado_entregue_em = case when p_entregue then now() end, mercado_entregue_por = case when p_entregue then auth.uid() end
   where id = p_pedido;
  perform set_config('app.mercado_ok', '', true);
  return case when p_entregue then now() end;
end $$;
revoke all on function public.mercado_entregue(bigint, boolean) from public, anon;
grant execute on function public.mercado_entregue(bigint, boolean) to authenticated;

-- mercado dos pedidos na tela (cliente: os dele; administrador e equipe do painel: todos). WhatsApp do mercado só com o passeio confirmado
create or replace function public.meus_mercados(p_ids bigint[])
returns table (pedido bigint, mercado uuid, nome text, foto text, valor numeric, itens jsonb, whatsapp text, instagram text,
               entregue_em timestamptz, repasse text, neto numeric)
language sql stable security definer set search_path to 'public' as $$
  select p.id, m.id, m.nome, m.foto, p.mercado_valor,
         (select coalesce(jsonb_agg(case when public.e_admin() then x else x - 'neto' end), '[]'::jsonb) from jsonb_array_elements(coalesce(p.mercado_itens, '[]'::jsonb)) x),
         case when p.status = 'aprovado' and p.bloqueio_id is not null then m.whatsapp end, m.instagram,
         p.mercado_entregue_em,
         case when public.e_admin() then p.mercado_repasse end,
         case when public.e_admin() then p.mercado_neto end
    from public.pedidos p join public.mercados m on m.id = p.mercado
   where p.id = any(p_ids[1:300]) and auth.uid() is not null
     and (p.cliente = auth.uid() or public.e_admin() or exists (select 1 from public.papeis_painel pp where pp.user_id = auth.uid()))
$$;
revoke all on function public.meus_mercados(bigint[]) from public, anon;
grant execute on function public.meus_mercados(bigint[]) to authenticated;

-- marinheiro: entrega do mercado nos passeios que ele vê (mesmo filtro de passeios_marinheiro_v2)
create or replace function public.mercado_marinheiro()
returns table (bid bigint, nome text, whatsapp text, itens jsonb, entregue boolean)
language sql stable security definer set search_path to 'public' as $$
  select m.id, x.nome, x.whatsapp,
         (select coalesce(jsonb_agg(jsonb_build_object('nome', i->>'nome', 'detalhe', i->>'detalhe', 'qtd', i->'qtd')), '[]'::jsonb) from jsonb_array_elements(coalesce(p.mercado_itens, '[]'::jsonb)) i),
         p.mercado_entregue_em is not null
  from public.passeios_marinheiro_v2() m
  join public.pedidos p on p.bloqueio_id = m.id and p.status = 'aprovado' and p.mercado is not null
  join public.mercados x on x.id = p.mercado
$$;
revoke all on function public.mercado_marinheiro() from public, anon;
grant execute on function public.mercado_marinheiro() to authenticated;

-- ===== página de pagamento: pôr, trocar itens ou tirar antes de pagar (só o servidor, depois de conferir o link) =====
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
      when sqlerrm like 'MERCADO_MINIMO%' then 'minimo' when sqlerrm like 'MERCADO_PACOTE%' then 'pacote' when sqlerrm like 'MERCADO_ITENS%' then 'itens' else 'indisponivel' end);
  end;
  return jsonb_build_object('ok', true, 'valor', p.mercado_valor);
end $$;
revoke all on function public.mercado_pedido(bigint, uuid, jsonb) from public, anon, authenticated;
grant execute on function public.mercado_pedido(bigint, uuid, jsonb) to service_role;

-- logo do mercado no bucket das lanchas: pasta mercado-<id> (só ele ou o administrador envia)
create or replace function public.pode_editar_jetski_pasta(pasta text)
returns boolean language sql stable security definer set search_path to 'public' as $$
  select case
    when pasta ~ '^jetski-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then public.pode_jetski(substr(pasta, 8)::uuid)
    when pasta ~ '^fotografo-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then public.pode_fotografo(substr(pasta, 11)::uuid)
    when pasta ~ '^barman-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then public.pode_barman(substr(pasta, 8)::uuid)
    when pasta ~ '^mercado-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then public.pode_mercado(substr(pasta, 9)::uuid)
    else false end
$$;

-- ===== o mercado entra em tudo que soma o valor pago online (sinal + jetski + fotógrafo + kits de pesca + barman) =====
do $do$
declare fn text; f text; g text;
begin
  foreach fn in array array['public.valor_online(public.pedidos)', 'public._convite_pagar(uuid,uuid)', 'public.ativar_conta_cliente(bigint,text)',
                            'public.conversao_paypal()', 'public.dono_aprovar(uuid)', 'public.liberar_sinal(bigint,numeric)',
                            'public.mb_libera_sinal_sozinho()', 'public.alterar_pedido(bigint,text,text,text,numeric,numeric)',
                            'public.trocar_horario_pedido(bigint,text)'] loop
    begin
      f := pg_get_functiondef(fn::regprocedure);
    exception when others then raise exception 'mercado: função % não encontrada (%)', fn, sqlerrm;
    end;
    if position('mercado_valor' in f) > 0 then continue; end if; -- já trocada
    g := f;
    g := replace(g, 'coalesce(p.barman_valor,0)', 'coalesce(p.barman_valor,0) + coalesce(p.mercado_valor,0)');
    g := replace(g, 'coalesce(p.barman_valor, 0)', 'coalesce(p.barman_valor, 0) + coalesce(p.mercado_valor, 0)');
    g := replace(g, 'coalesce(pd.barman_valor, 0)', 'coalesce(pd.barman_valor, 0) + coalesce(pd.mercado_valor, 0)');
    g := replace(g, 'coalesce(new.barman_valor, 0)', 'coalesce(new.barman_valor, 0) + coalesce(new.mercado_valor, 0)');
    g := replace(g, 'coalesce(barman_valor, 0) into ok, jn', 'coalesce(barman_valor, 0) + coalesce(mercado_valor, 0) into ok, jn');
    g := replace(g, 'pesca_valor, barman_valor into pd', 'pesca_valor, barman_valor, mercado_valor into pd');
    g := replace(g, 'pesca_valor, barman_valor, cliente into pd', 'pesca_valor, barman_valor, mercado_valor, cliente into pd');
    if g = f then raise exception 'mercado: nada para trocar em %', fn; end if;
    execute g;
  end loop;
end $do$;

-- trocas pontuais (mesmo método do barman: se não achar o trecho, para tudo)
create or replace function public._mercado_troca(fn text, de text, para text)
returns void language plpgsql set search_path to 'public' as $$
declare d text;
begin
  d := pg_get_functiondef(fn::regprocedure);
  if position(para in d) > 0 then return; end if; -- já trocado
  if position(de in d) = 0 then raise exception 'mercado: trecho não achado em %: %', fn, left(de, 80); end if;
  execute replace(d, de, para);
end $$;
do $$ begin
  -- crédito: o mercado ainda não pago volta para o cliente junto com o sinal
  perform public._mercado_troca('public.virar_credito(bigint,date,numeric)',
    'and p.barman_valor > 0 and p.barman_repasse is null), 0));',
    'and p.barman_valor > 0 and p.barman_repasse is null), 0) + coalesce((select sum(p.mercado_valor) from public.pedidos p where p.bloqueio_id = bid and p.status in (''aprovado'', ''pendente'') and p.mercado_valor > 0 and p.mercado_repasse is null), 0));');
  -- cliente muda a data sozinho na página de pagamento: com bebidas do mercado, quem muda é o atendimento
  perform public._mercado_troca('public._cliente_muda_bloqueio(pedidos)', 'or p.barman is not null', 'or p.barman is not null or p.mercado is not null');
  -- na hora de pagar: passou do prazo do mercado entregar
  perform public._mercado_troca('public.pp_vaga(bigint,boolean)', 'fotografo, barman into p from pedidos where id = pid;', 'fotografo, barman, mercado into p from pedidos where id = pid;');
  perform public._mercado_troca('public.pp_vaga(bigint,boolean)', '  if exists (select 1 from pedidos o join pagamentos_asaas a on a.pedido = o.id',
    $q$  if p.mercado is not null and (public.mercado_tarde(p.mercado, p.data, p.horario, p.hora_ini::text)
       or not exists (select 1 from mercados x where x.id = p.mercado and x.ativo)) then
    return 'mercado';
  end if;
  if exists (select 1 from pedidos o join pagamentos_asaas a on a.pedido = o.id$q$);
end $$;
drop function if exists public._mercado_troca(text, text, text);

-- avisos (edge notificar, rodada "fim"): uma vez cada
create table if not exists public.mercado_avisos (
  pedido_id bigint not null references public.pedidos(id) on delete cascade,
  quem text not null check (quem in ('m', 'c', 'a')),
  tipo text not null check (tipo in ('conf', 'vespera', 'hoje', 'falta')),
  assinatura text,
  em timestamptz not null default now(),
  primary key (pedido_id, quem, tipo)
);
alter table public.mercado_avisos enable row level security;
revoke all on public.mercado_avisos from anon, authenticated;
grant all on public.mercado_avisos to service_role;

-- registro de auditoria (mesma função dos pedidos)
do $$ begin
  if exists (select 1 from pg_proc where proname = '_auditar' and pronamespace = 'public'::regnamespace) then
    execute 'create or replace trigger zz_auditar after insert or update or delete on public.mercados for each row execute function public._auditar()';
    execute 'create or replace trigger zz_auditar after insert or update or delete on public.mercado_produtos for each row execute function public._auditar()';
  end if;
end $$;

-- Duo Market (Thiago Pires, THIAGO69): papel de mercado, ainda ESCONDIDO no site (Rodrigo liga depois que o Thiago conferir os preços)
do $$ declare u uuid; v uuid; begin
  select user_id into u from public.vendedores where upper(codigo) = 'THIAGO69';
  if u is null or exists (select 1 from public.mercados where user_id = u) then return; end if;
  insert into public.mercados (user_id, nome, foto, bio)
    values (u, 'Duo Market', 'https://www.lanchaembuzios.com.br/img/parceiros/thiago69.png',
            'Mercado, padaria e restaurante em Búzios. Entregamos as bebidas e comidas direto na lancha, antes do embarque.')
    returning id into v;
  perform public._mercado_catalogo_inicial(v);
end $$;
