-- publicar: auto
-- Barman a bordo (Rodrigo 2026-12-16, conversa "Vender serviço de barman no site").
-- Mesmo esquema do fotógrafo, com estas diferenças:
-- * Só por EMPRESA (primeira: Cocktail Dreams, do Patrick). A empresa cadastra a equipe e escolhe quem vai em cada passeio.
--   O cliente vê só a empresa.
-- * Só em DIÁRIA COMPLETA (horario = 'dia'): passeio de 4 horas não (atrapalha a logística).
-- * Só com pelo menos 24 HORAS de antecedência do início do passeio (o administrador pode passar por cima).
-- * O barman ocupa um lugar na lancha (com fotógrafo também, são dois lugares).
-- * Nenhuma bebida inclusa. O cliente leva o que quiser ou marca itens do cardápio da empresa (garrafas, frutas...),
--   que o barman leva. Diária da empresa (padrão R$ 400) e o preço de cada item são o LÍQUIDO da empresa; a comissão da
--   Búzios vai por cima (padrão 15%, só o administrador muda), arredondada de R$ 5 em R$ 5. O cliente vê só o preço final.
-- * Pago online junto com o sinal da lancha (igual ao fotógrafo). O líquido vai para a empresa pelo Asaas depois do passeio.
-- * Fica escondido (oculto) até o administrador mostrar no site.
-- Idempotente.

-- ===== tabelas =====
create table if not exists public.barmans (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null unique references auth.users(id) on delete cascade,
  nome text not null check (char_length(nome) between 1 and 60),
  foto text check (foto is null or char_length(foto) <= 400),
  fotos jsonb not null default '[]'::jsonb check (jsonb_typeof(fotos) = 'array' and jsonb_array_length(fotos) <= 8),
  bio text check (bio is null or char_length(bio) <= 500),
  instagram text check (instagram is null or instagram ~ '^[A-Za-z0-9._]{1,30}$'),
  whatsapp text check (whatsapp is null or char_length(whatsapp) <= 30),
  diaria numeric check (diaria is null or (diaria >= 150 and diaria <= 2000)),
  vagas int not null default 1 check (vagas between 1 and 20),
  comissao_pct int not null default 15 check (comissao_pct between 0 and 30),
  ativo boolean not null default true,
  oculto boolean not null default true,
  perfil_aviso_em timestamptz,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);
alter table public.barmans enable row level security;

-- cardápio da empresa: o que o barman pode levar (preço = líquido da empresa por unidade)
create table if not exists public.barman_bebidas (
  id bigint generated always as identity primary key,
  barman uuid not null references public.barmans(id) on delete cascade,
  nome text not null check (char_length(btrim(nome)) between 2 and 60),
  detalhe text check (detalhe is null or char_length(detalhe) <= 60),
  neto numeric not null check (neto >= 1 and neto <= 5000),
  ordem int not null default 0,
  ativo boolean not null default true,
  criado_em timestamptz not null default now()
);
create index if not exists barman_bebidas_barman on public.barman_bebidas (barman) where ativo;
alter table public.barman_bebidas enable row level security;

-- dias da empresa: cada passeio ocupa uma vaga do dia (1..vagas); dia fechado = bloqueio (vaga 0) fecha a empresa inteira
create table if not exists public.barman_dias (
  id bigint generated always as identity primary key,
  barman uuid not null references public.barmans(id) on delete cascade,
  data date not null,
  tipo text not null default 'bloqueio' check (tipo in ('bloqueio', 'passeio')),
  vaga int not null default 1,
  pedido_id bigint references public.pedidos(id) on delete set null,
  obs text check (obs is null or char_length(obs) <= 120),
  criado_por uuid default auth.uid(),
  criado_em timestamptz not null default now(),
  removido_em timestamptz
);
alter table public.barman_dias enable row level security;
create unique index if not exists barman_dias_vaga on public.barman_dias (barman, data, vaga) where removido_em is null;
create index if not exists barman_dias_pedido on public.barman_dias (pedido_id) where removido_em is null;

-- equipe (nome e WhatsApp; não precisam de conta no app) e quem vai em cada passeio
create table if not exists public.barman_equipe (
  id bigint generated always as identity primary key,
  barman uuid not null references public.barmans(id) on delete cascade,
  nome text not null check (length(trim(nome)) between 2 and 60),
  whatsapp text,
  ativo boolean not null default true,
  criado_em timestamptz not null default now()
);
create index if not exists barman_equipe_barman on public.barman_equipe (barman) where ativo;
alter table public.barman_equipe enable row level security;

create table if not exists public.barman_quem (
  pedido_id bigint primary key references public.pedidos(id) on delete cascade,
  membro bigint not null references public.barman_equipe(id),
  por uuid,
  em timestamptz not null default now()
);
alter table public.barman_quem enable row level security;

alter table public.pedidos add column if not exists barman uuid references public.barmans(id);
alter table public.pedidos add column if not exists barman_itens jsonb;        -- [{id, nome, detalhe, qtd, valor, neto}] (o banco preenche)
alter table public.pedidos add column if not exists barman_valor numeric;      -- o que o cliente paga (diária + itens, com a comissão)
alter table public.pedidos add column if not exists barman_neto numeric;       -- o que a empresa recebe (diária + itens)
alter table public.pedidos add column if not exists barman_pct int;            -- comissão da Búzios no momento do pedido
alter table public.pedidos add column if not exists barman_repasse text;       -- 'asaas:<id>' (ou 'asaas:enviando')
alter table public.pedidos add column if not exists barman_repasse_em timestamptz;
create index if not exists pedidos_barman on public.pedidos (barman) where barman is not null;
-- o cliente manda só a empresa e os itens com quantidade; valor e líquido o banco calcula
grant insert (barman, barman_itens) on public.pedidos to authenticated;

-- leitura só pelas funções abaixo (escrita idem)
revoke all on public.barmans, public.barman_bebidas, public.barman_dias, public.barman_equipe, public.barman_quem from anon, authenticated;

-- ===== regras =====
-- valor do cliente: líquido + comissão da Búzios (arredondada de R$ 5 em R$ 5)
create or replace function public.barman_valor(neto numeric, pct int)
returns numeric language sql immutable set search_path to 'public' as $$
  select case when neto is null or neto <= 0 then null
    else neto + round(neto * greatest(least(coalesce(pct, 15), 30), 0) / 100.0 / 5) * 5 end
$$;

create or replace function public.pode_barman(b uuid)
returns boolean language sql stable security definer set search_path to 'public' as $$
  select public.e_admin() or exists (select 1 from public.barmans x where x.id = b and x.user_id = auth.uid())
$$;
revoke all on function public.pode_barman(uuid) from public, anon;
grant execute on function public.pode_barman(uuid) to authenticated;

create or replace function public._barman_meu() returns uuid
language sql stable security definer set search_path to 'public' as $$
  select id from public.barmans where user_id = auth.uid() limit 1
$$;
revoke all on function public._barman_meu() from public, anon, authenticated;

-- antecedência mínima: 24 h antes do início do passeio (diária sem hora marcada começa às 10h), horário de Brasília
create or replace function public.barman_tarde(d date, horario text, hora_ini text)
returns boolean language sql stable set search_path to 'public' as $$
  select d is null or now() > ((d + coalesce(case when hora_ini ~ '^\d{1,2}:\d{2}' then hora_ini::time end,
           case horario when 'tarde' then time '14:00' when 'noite' then time '18:00' else time '10:00' end)) at time zone 'America/Sao_Paulo') - interval '24 hours'
$$;
grant execute on function public.barman_tarde(date, text, text) to anon, authenticated;

-- primeira vaga livre da empresa na data (null = lotada ou dia fechado). excl = pedido que já está nessa vaga
create or replace function public.barman_livre(b uuid, d date, excl bigint default null)
returns int language sql stable security definer set search_path to 'public' as $$
  select case
    when x.id is null or d is null then null
    when exists (select 1 from public.barman_dias k where k.barman = b and k.data = d and k.removido_em is null and k.tipo = 'bloqueio') then null
    else (select min(n)::int from generate_series(1, x.vagas) n
           where not exists (select 1 from public.barman_dias p where p.barman = b and p.data = d and p.removido_em is null
                               and p.tipo = 'passeio' and p.vaga = n and p.pedido_id is distinct from excl))
  end
  from (select (select id from public.barmans where id = b) id, coalesce((select vagas from public.barmans where id = b), 1) vagas) x
$$;
revoke all on function public.barman_livre(uuid, date, bigint) from public, anon, authenticated;

-- confere e põe o valor (da tela vem só a empresa e os itens com quantidade); a tela não muda depois de pedir
create or replace function public.tg_pedido_barman()
returns trigger language plpgsql security definer set search_path to 'public' as $$
declare b public.barmans; cap int; tela boolean := auth.uid() is not null and not public.e_admin(); adm boolean := public.e_admin();
  it jsonb; bb public.barman_bebidas; q int; vi numeric := 0; ni numeric := 0; itens jsonb := '[]'::jsonb; vistos bigint[] := '{}';
begin
  if tg_op = 'UPDATE' then
    if tela and (new.barman, new.barman_itens, new.barman_valor, new.barman_neto, new.barman_pct, new.barman_repasse, new.barman_repasse_em)
        is distinct from (old.barman, old.barman_itens, old.barman_valor, old.barman_neto, old.barman_pct, old.barman_repasse, old.barman_repasse_em)
        and coalesce(current_setting('app.barman_ok', true), '') <> '1' then
      new.barman := old.barman; new.barman_itens := old.barman_itens; new.barman_valor := old.barman_valor; new.barman_neto := old.barman_neto;
      new.barman_pct := old.barman_pct; new.barman_repasse := old.barman_repasse; new.barman_repasse_em := old.barman_repasse_em;
    end if;
    if (new.barman, new.barman_itens) is not distinct from (old.barman, old.barman_itens) then return new; end if; -- valor combinado fica
    if old.barman_repasse is not null then raise exception 'BARMAN_PAGO'; end if;
  else
    new.barman_repasse := null; new.barman_repasse_em := null;
  end if;
  if new.barman is null then
    new.barman_itens := null; new.barman_valor := null; new.barman_neto := null; new.barman_pct := null; return new;
  end if;
  select * into b from public.barmans where id = new.barman;
  if b.id is null or not b.ativo or b.diaria is null or (b.oculto and not adm and auth.uid() is not null) then raise exception 'BARMAN_INDISPONIVEL'; end if;
  if b.user_id = new.cliente then raise exception 'BARMAN_INDISPONIVEL'; end if;
  if not adm then
    if coalesce(new.horario, '') <> 'dia' then raise exception 'BARMAN_SO_DIA'; end if;
    if public.barman_tarde(new.data, new.horario, new.hora_ini::text) then raise exception 'BARMAN_TARDE'; end if;
  end if;
  -- ocupa um lugar (o fotógrafo, se tiver, ocupa outro)
  cap := public.lancha_capacidade(new.lancha);
  if cap is not null and coalesce(new.pessoas, 0) + 1 + (case when new.fotografo is not null then 1 else 0 end) > cap then raise exception 'BARMAN_LOTACAO'; end if;
  if public.barman_livre(new.barman, new.data, new.id) is null then raise exception 'BARMAN_OCUPADO'; end if;
  -- itens do cardápio: só da empresa escolhida, ativos, 1 a 20 de cada, sem repetir
  if new.barman_itens is not null and jsonb_typeof(new.barman_itens) <> 'array' then raise exception 'BARMAN_ITENS'; end if;
  if jsonb_array_length(coalesce(new.barman_itens, '[]'::jsonb)) > 30 then raise exception 'BARMAN_ITENS'; end if;
  for it in select x from jsonb_array_elements(coalesce(new.barman_itens, '[]'::jsonb)) x loop
    if jsonb_typeof(it) <> 'object' or coalesce(it->>'id', '') !~ '^\d{1,12}$' or coalesce(it->>'qtd', '') !~ '^\d{1,3}$' then raise exception 'BARMAN_ITENS'; end if;
    q := (it->>'qtd')::int;
    if q < 1 or q > 20 or ((it->>'id')::bigint = any(vistos)) then raise exception 'BARMAN_ITENS'; end if;
    select * into bb from public.barman_bebidas where id = (it->>'id')::bigint and barman = b.id and ativo;
    if bb.id is null then raise exception 'BARMAN_ITENS'; end if;
    vistos := vistos || bb.id;
    itens := itens || jsonb_build_array(jsonb_build_object('id', bb.id, 'nome', bb.nome, 'detalhe', bb.detalhe, 'qtd', q,
                                                           'neto', bb.neto, 'valor', public.barman_valor(bb.neto, b.comissao_pct)));
    ni := ni + q * bb.neto; vi := vi + q * public.barman_valor(bb.neto, b.comissao_pct);
  end loop;
  new.barman_itens := itens; new.barman_pct := b.comissao_pct;
  new.barman_neto := b.diaria + ni; new.barman_valor := public.barman_valor(b.diaria, b.comissao_pct) + vi;
  return new;
end $$;
revoke all on function public.tg_pedido_barman() from public, anon, authenticated;
drop trigger if exists pedido_barman on public.pedidos;
create trigger pedido_barman before insert or update on public.pedidos
  for each row execute function public.tg_pedido_barman();

-- pagamento confirmando com a empresa lotada (prazo vencido): nunca derruba; avisa o cliente no chat e o administrador resolve
create or replace function public.barman_avisa_conflito(pid bigint)
returns void language plpgsql security definer set search_path to 'public' as $$
declare p public.pedidos; cid bigint; tx text;
begin
  select * into p from public.pedidos where id = pid;
  if p.id is null or p.cliente is null then return; end if;
  if exists (select 1 from public.mensagens m where m.pedido = pid and m.sistema = 'barman-conflito') then return; end if;
  select id into cid from public.conversas where tipo = 'suporte' and cliente = p.cliente;
  if cid is null then return; end if;
  tx := format('O barman que você escolheu para %s ficou sem vaga enquanto o prazo de pagamento estava vencido. A Búzios Lanchas vai falar com você aqui para resolver ou devolver o valor dele.', to_char(p.data, 'DD/MM'));
  insert into public.mensagens(conversa, autor, texto, sistema, pedido) values (cid, null, tx, 'barman-conflito', p.id);
  update public.conversas set ultima_em = now(), ultima_msg = left(tx, 80), encerrada_em = null where id = cid;
exception when others then null;
end $$;
revoke all on function public.barman_avisa_conflito(bigint) from public, anon, authenticated;

-- a vaga da empresa fica presa enquanto o pedido está vivo (pendente no prazo ou pago) e solta quando ele cai
create or replace function public.tg_pedido_barman_dia()
returns trigger language plpgsql security definer set search_path to 'public' as $$
declare vivo boolean := new.barman is not null and coalesce(new.motivo, '') <> 'credito'
    and (new.status = 'aprovado' or (new.status = 'pendente' and (new.prazo_vencido_em is null or new.comprovante_em is not null)));
  u public.barman_dias; vg int;
begin
  select * into u from public.barman_dias where pedido_id = new.id and removido_em is null limit 1;
  if not vivo then
    if u.id is not null then update public.barman_dias set removido_em = now() where id = u.id; end if;
    if new.barman is null then delete from public.barman_quem where pedido_id = new.id; end if;
    return null;
  end if;
  if u.id is null then
    vg := public.barman_livre(new.barman, new.data, new.id);
    begin
      if vg is null then raise unique_violation; end if;
      insert into public.barman_dias (barman, data, tipo, pedido_id, criado_por, vaga) values (new.barman, new.data, 'passeio', new.id, new.cliente, vg);
    exception when unique_violation then
      if tg_op = 'UPDATE' and new.status = 'aprovado' then
        raise warning 'BARMAN_CONFLITO pedido % pago mas a empresa ficou sem vaga', new.id;
        perform public.barman_avisa_conflito(new.id);
      else
        raise exception 'BARMAN_OCUPADO';
      end if;
    end;
  elsif (u.barman, u.data) is distinct from (new.barman, new.data) then
    vg := public.barman_livre(new.barman, new.data, new.id);
    begin
      if vg is null then raise unique_violation; end if;
      update public.barman_dias set barman = new.barman, data = new.data, vaga = vg where id = u.id;
      if u.barman is distinct from new.barman then delete from public.barman_quem where pedido_id = new.id; end if;
    exception when unique_violation then raise exception 'BARMAN_OCUPADO';
    end;
  end if;
  return null;
end $$;
revoke all on function public.tg_pedido_barman_dia() from public, anon, authenticated;
drop trigger if exists pedido_barman_dia on public.pedidos;
create trigger pedido_barman_dia after insert or update on public.pedidos
  for each row execute function public.tg_pedido_barman_dia();

-- ===== site: empresas à venda (sem WhatsApp nem conta) =====
create or replace function public.barmans_site(p_data date default null)
returns jsonb language sql stable security definer set search_path to 'public' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', b.id, 'nome', b.nome, 'foto', b.foto, 'fotos', b.fotos, 'bio', b.bio, 'instagram', b.instagram,
      'valor', public.barman_valor(b.diaria, b.comissao_pct),
      'livre', p_data is null or public.barman_livre(b.id, p_data) is not null,
      'itens', coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'nome', i.nome, 'detalhe', i.detalhe, 'valor', public.barman_valor(i.neto, b.comissao_pct))
                                 order by i.ordem, i.nome)
                           from public.barman_bebidas i where i.barman = b.id and i.ativo), '[]'::jsonb))
    order by public.barman_valor(b.diaria, b.comissao_pct), b.nome), '[]'::jsonb)
  from public.barmans b
  where b.ativo and not b.oculto and b.diaria is not null and b.foto is not null
$$;
revoke all on function public.barmans_site(date) from public;
grant execute on function public.barmans_site(date) to anon, authenticated, service_role;

-- ===== administrador =====
-- cardápio inicial (Rodrigo 2026-12-16: "bota as mais famosinhas", um pouco acima do mercado; a empresa e o administrador ajustam)
create or replace function public._barman_cardapio_inicial(b uuid)
returns void language plpgsql security definer set search_path to 'public' as $$
begin
  if exists (select 1 from public.barman_bebidas where barman = b) then return; end if;
  insert into public.barman_bebidas (barman, nome, detalhe, neto, ordem) values
    (b, 'Vodka Absolut', 'garrafa 1 L', 130, 10),
    (b, 'Vodka Smirnoff', 'garrafa 998 ml', 60, 20),
    (b, 'Vodka Grey Goose', 'garrafa 750 ml', 285, 30),
    (b, 'Gin Tanqueray', 'garrafa 750 ml', 165, 40),
    (b, 'Gin Beefeater', 'garrafa 750 ml', 130, 50),
    (b, 'Gin Bombay Sapphire', 'garrafa 750 ml', 155, 60),
    (b, 'Whisky Johnnie Walker Red Label', 'garrafa 1 L', 130, 70),
    (b, 'Whisky Johnnie Walker Black Label', 'garrafa 1 L', 250, 80),
    (b, 'Rum Bacardi Carta Blanca', 'garrafa 980 ml', 70, 90),
    (b, 'Cachaça Sagatiba Pura', 'garrafa 700 ml', 60, 100),
    (b, 'Aperol', 'garrafa 750 ml', 70, 110),
    (b, 'Espumante Chandon Brut', 'garrafa 750 ml', 130, 120),
    (b, 'Cerveja Heineken long neck', '12 unidades', 115, 130),
    (b, 'Água tônica Schweppes', '6 latas', 40, 140),
    (b, 'Energético Red Bull', '4 latas', 50, 150),
    (b, 'Frutas para drinks', 'limão, morango, maracujá e laranja', 80, 160);
end $$;
revoke all on function public._barman_cardapio_inicial(uuid) from public, anon, authenticated;

-- dar o papel de barman (empresa) a uma conta: diária padrão R$ 400 e cardápio inicial; continua escondida no site
create or replace function public.barman_tornar(p_uid uuid)
returns uuid language plpgsql security definer set search_path to 'public', 'auth' as $$
declare v uuid; nm text;
begin
  if not public.e_admin() then raise exception 'SO_ADMIN'; end if;
  if not exists (select 1 from auth.users where id = p_uid) then raise exception 'SEM_CONTA'; end if;
  select id into v from public.barmans where user_id = p_uid;
  if v is not null then update public.barmans set ativo = true, atualizado_em = now() where id = v; perform public._barman_cardapio_inicial(v); return v; end if;
  select coalesce(nullif(btrim(c.nome), ''), nullif(btrim(x.raw_user_meta_data->>'full_name'), ''), nullif(btrim(x.raw_user_meta_data->>'name'), ''))
    into nm from auth.users x left join public.clientes c on c.user_id = x.id where x.id = p_uid;
  insert into public.barmans (user_id, nome, diaria, vagas) values (p_uid, left(coalesce(nm, 'Barman'), 60), 400, 2) returning id into v;
  perform public._barman_cardapio_inicial(v);
  return v;
end $$;
revoke all on function public.barman_tornar(uuid) from public, anon;
grant execute on function public.barman_tornar(uuid) to authenticated;

-- tirar o papel (para de vender; passeios já marcados continuam)
create or replace function public.barman_remover(p_uid uuid)
returns boolean language plpgsql security definer set search_path to 'public' as $$
begin
  if not public.e_admin() then raise exception 'SO_ADMIN'; end if;
  update public.barmans set ativo = false, oculto = true, atualizado_em = now() where user_id = p_uid;
  return found;
end $$;
revoke all on function public.barman_remover(uuid) from public, anon;
grant execute on function public.barman_remover(uuid) to authenticated;

create or replace function public.barmans_admin()
returns table (id uuid, user_id uuid, nome text, foto text, diaria numeric, comissao_pct int, valor numeric, vagas int, ativo boolean, oculto boolean,
               conta_ok boolean, proximos int, equipe int, itens int)
language sql stable security definer set search_path to 'public' as $$
  select b.id, b.user_id, b.nome, b.foto, b.diaria, b.comissao_pct, public.barman_valor(b.diaria, b.comissao_pct), b.vagas, b.ativo, b.oculto,
         exists (select 1 from public.asaas_contas c where c.user_id = b.user_id and c.aprovada_em is not null),
         (select count(*)::int from public.barman_dias d where d.barman = b.id and d.tipo = 'passeio' and d.removido_em is null
            and d.data >= (now() at time zone 'America/Sao_Paulo')::date),
         (select count(*)::int from public.barman_equipe e where e.barman = b.id and e.ativo),
         (select count(*)::int from public.barman_bebidas i where i.barman = b.id and i.ativo)
  from public.barmans b where public.e_admin() order by b.ativo desc, b.nome
$$;
revoke all on function public.barmans_admin() from public, anon;
grant execute on function public.barmans_admin() to authenticated;

-- ===== a própria empresa (ou o administrador) =====
create or replace function public.barman_meu(p_barman uuid default null)
returns jsonb language sql stable security definer set search_path to 'public' as $$
  select to_jsonb(b) - 'user_id' - 'perfil_aviso_em'
         || jsonb_build_object('valor', case when public.e_admin() then public.barman_valor(b.diaria, b.comissao_pct) end)
    from public.barmans b
   where b.id = coalesce(p_barman, public._barman_meu()) and public.pode_barman(b.id)
$$;
revoke all on function public.barman_meu(uuid) from public, anon;
grant execute on function public.barman_meu(uuid) to authenticated;

create or replace function public.barman_salvar(p jsonb)
returns uuid language plpgsql security definer set search_path to 'public' as $$
declare v_id uuid := nullif(p->>'id', '')::uuid; v public.barmans; adm boolean := public.e_admin(); d numeric; n int;
begin
  if auth.uid() is null then raise exception 'SEM_LOGIN'; end if;
  if v_id is null then v_id := public._barman_meu(); end if;
  if v_id is null or not public.pode_barman(v_id) then raise exception 'SEM_PERMISSAO'; end if;
  select * into v from public.barmans where id = v_id for update;
  if p ? 'nome' then v.nome := left(coalesce(nullif(btrim(p->>'nome'), ''), v.nome), 60); end if;
  if p ? 'bio' then v.bio := nullif(left(btrim(coalesce(p->>'bio', '')), 500), ''); end if;
  if p ? 'whatsapp' then v.whatsapp := nullif(left(btrim(coalesce(p->>'whatsapp', '')), 30), ''); end if;
  if p ? 'instagram' then
    v.instagram := nullif(regexp_replace(btrim(coalesce(p->>'instagram', '')), '^@|^https?://(www\.)?instagram\.com/|/$', '', 'g'), '');
    if v.instagram is not null and v.instagram !~ '^[A-Za-z0-9._]{1,30}$' then raise exception 'INSTAGRAM'; end if;
  end if;
  if p ? 'diaria' then
    d := nullif(p->>'diaria', '')::numeric;
    if d is null or d < 150 or d > 2000 then raise exception 'DIARIA'; end if;
    v.diaria := round(d);
  end if;
  if p ? 'vagas' then
    n := nullif(p->>'vagas', '')::int;
    if n is null or n < 1 or n > 20 then raise exception 'VAGAS'; end if;
    v.vagas := n;
  end if;
  if p ? 'foto' then
    v.foto := nullif(p->>'foto', '');
    if v.foto is not null and v.foto !~ ('^https://sqoperylsqcbcjpcrlnp\.supabase\.co/storage/v1/object/public/lanchas/barman-' || v_id::text || '/[A-Za-z0-9._-]+$')
       and v.foto !~ '^https://lh3\.googleusercontent\.com/[A-Za-z0-9._~=/-]{1,350}$' then raise exception 'FOTOS'; end if;
  end if;
  if p ? 'fotos' then
    if jsonb_typeof(p->'fotos') <> 'array' or jsonb_array_length(p->'fotos') > 8 then raise exception 'FOTOS'; end if;
    if exists (select 1 from jsonb_array_elements_text(p->'fotos') x
               where x !~ ('^https://sqoperylsqcbcjpcrlnp\.supabase\.co/storage/v1/object/public/lanchas/barman-' || v_id::text || '/[A-Za-z0-9._-]+$')) then raise exception 'FOTOS'; end if;
    v.fotos := p->'fotos';
  end if;
  if adm and p ? 'comissao_pct' then
    n := nullif(p->>'comissao_pct', '')::int;
    if n is null or n < 0 or n > 30 then raise exception 'COMISSAO'; end if;
    v.comissao_pct := n;
  end if;
  if adm and p ? 'oculto' then v.oculto := coalesce((p->>'oculto')::boolean, true); end if;
  if adm and p ? 'ativo' then v.ativo := coalesce((p->>'ativo')::boolean, true); end if;
  -- para aparecer no site: logo/foto e diária
  if not v.oculto and v.foto is null then raise exception 'SEM_FOTO'; end if;
  if not v.oculto and v.diaria is null then raise exception 'DIARIA'; end if;
  update public.barmans set nome = v.nome, bio = v.bio, whatsapp = v.whatsapp, instagram = v.instagram, diaria = v.diaria, vagas = v.vagas,
    foto = v.foto, fotos = v.fotos, comissao_pct = v.comissao_pct, oculto = v.oculto, ativo = v.ativo, atualizado_em = now()
   where id = v_id;
  return v_id;
end $$;
revoke all on function public.barman_salvar(jsonb) from public, anon;
grant execute on function public.barman_salvar(jsonb) to authenticated;

-- cardápio: a empresa vê o líquido dela; o administrador vê também o preço do cliente
create or replace function public.barman_bebidas_minhas(p_barman uuid default null)
returns table (id bigint, nome text, detalhe text, neto numeric, valor numeric, ativo boolean, ordem int)
language sql stable security definer set search_path to 'public' as $$
  select i.id, i.nome, i.detalhe, i.neto, case when public.e_admin() then public.barman_valor(i.neto, b.comissao_pct) end, i.ativo, i.ordem
    from public.barman_bebidas i join public.barmans b on b.id = i.barman
   where i.barman = coalesce(p_barman, public._barman_meu()) and public.pode_barman(i.barman)
   order by i.ativo desc, i.ordem, i.nome
$$;
revoke all on function public.barman_bebidas_minhas(uuid) from public, anon;
grant execute on function public.barman_bebidas_minhas(uuid) to authenticated;

-- cria (p_id null), edita ou tira do cardápio (p_ativo false). Pedidos já feitos guardam o preço da hora
create or replace function public.barman_bebida_salvar(p_id bigint, p_nome text, p_detalhe text, p_neto numeric, p_ativo boolean default true, p_barman uuid default null)
returns bigint language plpgsql security definer set search_path to 'public' as $$
declare b uuid := coalesce(p_barman, public._barman_meu()); v_id bigint;
begin
  if b is null or not public.pode_barman(b) then raise exception 'SEM_PERMISSAO'; end if;
  if p_id is not null and not exists (select 1 from public.barman_bebidas where id = p_id and barman = b) then raise exception 'NAO_E_SEU'; end if;
  if p_id is not null and not coalesce(p_ativo, true) then
    update public.barman_bebidas set ativo = false where id = p_id; return p_id;
  end if;
  if length(btrim(coalesce(p_nome, ''))) < 2 then raise exception 'NOME'; end if;
  if p_neto is null or p_neto < 1 or p_neto > 5000 then raise exception 'PRECO'; end if;
  if p_id is null then
    if (select count(*) from public.barman_bebidas where barman = b and ativo) >= 60 then raise exception 'LIMITE'; end if;
    insert into public.barman_bebidas (barman, nome, detalhe, neto, ordem)
      values (b, left(btrim(p_nome), 60), nullif(left(btrim(coalesce(p_detalhe, '')), 60), ''), round(p_neto),
              coalesce((select max(ordem) from public.barman_bebidas where barman = b), 0) + 10)
      returning id into v_id;
    return v_id;
  end if;
  update public.barman_bebidas set nome = left(btrim(p_nome), 60), detalhe = nullif(left(btrim(coalesce(p_detalhe, '')), 60), ''), neto = round(p_neto), ativo = true
   where id = p_id;
  return p_id;
end $$;
revoke all on function public.barman_bebida_salvar(bigint, text, text, numeric, boolean, uuid) from public, anon;
grant execute on function public.barman_bebida_salvar(bigint, text, text, numeric, boolean, uuid) to authenticated;

-- calendário: fechar/abrir um dia (fecha a empresa inteira; dia com passeio marcado não fecha)
create or replace function public.barman_bloquear(p_data date, p_bloquear boolean, p_obs text default null, p_barman uuid default null)
returns boolean language plpgsql security definer set search_path to 'public' as $$
declare b uuid := coalesce(p_barman, public._barman_meu()); hoje date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  if auth.uid() is null then raise exception 'SEM_LOGIN'; end if;
  if b is null or not public.pode_barman(b) then raise exception 'SEM_PERMISSAO'; end if;
  if p_data is null or p_data < hoje or p_data > hoje + interval '2 years' then raise exception 'DATA'; end if;
  if p_bloquear then
    if exists (select 1 from public.barman_dias where barman = b and data = p_data and removido_em is null and tipo = 'bloqueio') then return true; end if;
    if exists (select 1 from public.barman_dias where barman = b and data = p_data and removido_em is null and tipo = 'passeio') then raise exception 'TEM_PASSEIO'; end if;
    insert into public.barman_dias (barman, data, tipo, vaga, obs) values (b, p_data, 'bloqueio', 0, nullif(left(btrim(coalesce(p_obs, '')), 120), ''));
  else
    update public.barman_dias set removido_em = now() where barman = b and data = p_data and removido_em is null and tipo = 'bloqueio';
  end if;
  return true;
end $$;
revoke all on function public.barman_bloquear(date, boolean, text, uuid) from public, anon;
grant execute on function public.barman_bloquear(date, boolean, text, uuid) to authenticated;

-- agenda da empresa: dias fechados e passeios. Nome e WhatsApp do cliente só depois do sinal pago. Só o que a empresa recebe.
create or replace function public.barman_agenda(p_barman uuid default null)
returns table (data date, tipo text, obs text, pedido bigint, lancha text, horario text, hora_ini text, hora_fim text, embarque text,
               pessoas int, pago boolean, cliente text, whatsapp text, neto numeric, itens jsonb, membro bigint, repasse text)
language plpgsql stable security definer set search_path to 'public' as $$
declare b uuid := coalesce(p_barman, public._barman_meu());
begin
  if b is null or not public.pode_barman(b) then return; end if;
  return query
  select d.data, d.tipo, d.obs, p.id, l.nome, p.horario,
         coalesce(an.hora_ini, p.hora_ini)::text, coalesce(an.hora_fim, p.hora_fim)::text, coalesce(an.embarque, p.embarque),
         coalesce(an.pessoas, p.pessoas)::int, p.status = 'aprovado',
         case when p.status = 'aprovado' then coalesce(nullif(btrim(an.cliente), ''), c.nome) end,
         case when p.status = 'aprovado' then coalesce(nullif(btrim(an.telefone), ''), c.whatsapp) end,
         p.barman_neto,
         (select coalesce(jsonb_agg(x - 'valor'), '[]'::jsonb) from jsonb_array_elements(coalesce(p.barman_itens, '[]'::jsonb)) x),
         q.membro, p.barman_repasse
    from public.barman_dias d
    left join public.pedidos p on p.id = d.pedido_id
    left join public.lanchas l on l.slug = p.lancha
    left join public.anotacoes an on an.bloqueio_id = p.bloqueio_id
    left join public.clientes c on c.user_id = p.cliente
    left join public.barman_quem q on q.pedido_id = p.id
   where d.barman = b and d.removido_em is null and d.data >= (now() at time zone 'America/Sao_Paulo')::date - 60
   order by d.data, d.vaga;
end $$;
revoke all on function public.barman_agenda(uuid) from public, anon;
grant execute on function public.barman_agenda(uuid) to authenticated;

-- equipe
create or replace function public.barman_equipe_meus(p_barman uuid default null)
returns table (id bigint, nome text, whatsapp text)
language sql stable security definer set search_path to 'public' as $$
  select e.id, e.nome, e.whatsapp from public.barman_equipe e
   where e.barman = coalesce(p_barman, public._barman_meu()) and public.pode_barman(e.barman) and e.ativo order by e.nome
$$;
revoke all on function public.barman_equipe_meus(uuid) from public, anon;
grant execute on function public.barman_equipe_meus(uuid) to authenticated;

create or replace function public.barman_equipe_salvar(p_id bigint, p_nome text, p_wa text default null, p_ativo boolean default true, p_barman uuid default null)
returns bigint language plpgsql security definer set search_path to 'public' as $$
declare b uuid := coalesce(p_barman, public._barman_meu()); v_id bigint;
begin
  if b is null or not public.pode_barman(b) then raise exception 'SEM_PERMISSAO'; end if;
  if p_id is null then
    if length(trim(coalesce(p_nome, ''))) < 2 then raise exception 'NOME'; end if;
    if (select count(*) from public.barman_equipe where barman = b and ativo) >= 60 then raise exception 'LIMITE'; end if;
    insert into public.barman_equipe (barman, nome, whatsapp) values (b, left(trim(p_nome), 60), nullif(left(trim(coalesce(p_wa, '')), 30), ''))
      returning id into v_id;
    return v_id;
  end if;
  if not exists (select 1 from public.barman_equipe where id = p_id and barman = b) then raise exception 'NAO_E_SEU'; end if;
  if not coalesce(p_ativo, true) then
    -- sai da equipe: solta os passeios futuros dele (a empresa escolhe outro)
    delete from public.barman_quem q using public.pedidos p
     where q.membro = p_id and p.id = q.pedido_id and p.data >= (now() at time zone 'America/Sao_Paulo')::date;
    update public.barman_equipe set ativo = false where id = p_id;
    return p_id;
  end if;
  if length(trim(coalesce(p_nome, ''))) < 2 then raise exception 'NOME'; end if;
  update public.barman_equipe set nome = left(trim(p_nome), 60), whatsapp = nullif(left(trim(coalesce(p_wa, '')), 30), '') where id = p_id;
  return p_id;
end $$;
revoke all on function public.barman_equipe_salvar(bigint, text, text, boolean, uuid) from public, anon;
grant execute on function public.barman_equipe_salvar(bigint, text, text, boolean, uuid) to authenticated;

-- quem vai no passeio (p_membro null = ainda não sei). Um barman da equipe vai em um passeio por dia
create or replace function public.barman_quem_definir(p_pedido bigint, p_membro bigint)
returns text language plpgsql security definer set search_path to 'public' as $$
declare p record;
begin
  select id, barman, data, status into p from public.pedidos where id = p_pedido;
  if p.id is null or p.barman is null then raise exception 'PEDIDO'; end if;
  if not public.pode_barman(p.barman) then raise exception 'NAO_E_SEU'; end if;
  if p_membro is null then delete from public.barman_quem where pedido_id = p_pedido; return 'ok'; end if;
  if not exists (select 1 from public.barman_equipe where id = p_membro and barman = p.barman and ativo) then raise exception 'MEMBRO'; end if;
  if exists (select 1 from public.barman_quem q join public.pedidos o on o.id = q.pedido_id
              where q.membro = p_membro and q.pedido_id <> p_pedido and o.data = p.data and o.status in ('aprovado', 'pendente')) then
    raise exception 'MEMBRO_OCUPADO';
  end if;
  insert into public.barman_quem (pedido_id, membro, por) values (p_pedido, p_membro, auth.uid())
    on conflict (pedido_id) do update set membro = excluded.membro, por = excluded.por, em = now();
  return 'ok';
end $$;
revoke all on function public.barman_quem_definir(bigint, bigint) from public, anon;
grant execute on function public.barman_quem_definir(bigint, bigint) to authenticated;

-- barman dos pedidos na tela (cliente: os dele; administrador e equipe do painel: todos). WhatsApp da empresa só com o passeio confirmado
create or replace function public.meus_barmans(p_ids bigint[])
returns table (pedido bigint, barman uuid, nome text, foto text, valor numeric, itens jsonb, whatsapp text, instagram text, quem text, quem_wa text, repasse text)
language sql stable security definer set search_path to 'public' as $$
  select p.id, b.id, b.nome, b.foto, p.barman_valor,
         (select coalesce(jsonb_agg(case when public.e_admin() then x else x - 'neto' end), '[]'::jsonb) from jsonb_array_elements(coalesce(p.barman_itens, '[]'::jsonb)) x),
         case when p.status = 'aprovado' and p.bloqueio_id is not null then b.whatsapp end, b.instagram,
         case when public.e_admin() or exists (select 1 from public.papeis_painel pp where pp.user_id = auth.uid()) then e.nome end,
         case when public.e_admin() or exists (select 1 from public.papeis_painel pp where pp.user_id = auth.uid()) then e.whatsapp end,
         case when public.e_admin() then p.barman_repasse end
    from public.pedidos p join public.barmans b on b.id = p.barman
    left join public.barman_quem q on q.pedido_id = p.id
    left join public.barman_equipe e on e.id = q.membro
   where p.id = any(p_ids[1:300]) and auth.uid() is not null
     and (p.cliente = auth.uid() or public.e_admin() or exists (select 1 from public.papeis_painel pp where pp.user_id = auth.uid()))
$$;
revoke all on function public.meus_barmans(bigint[]) from public, anon;
grant execute on function public.meus_barmans(bigint[]) to authenticated;

-- marinheiro: barman que embarca nos passeios que ele vê (mesmo filtro de passeios_marinheiro_v2)
create or replace function public.barman_marinheiro()
returns table (bid bigint, nome text, whatsapp text, empresa text, falta boolean)
language sql stable security definer set search_path to 'public' as $$
  select m.id, e.nome, coalesce(e.whatsapp, b.whatsapp), b.nome, e.id is null
  from public.passeios_marinheiro_v2() m
  join public.pedidos p on p.bloqueio_id = m.id and p.status = 'aprovado' and p.barman is not null
  join public.barmans b on b.id = p.barman
  left join public.barman_quem q on q.pedido_id = p.id
  left join public.barman_equipe e on e.id = q.membro
$$;
revoke all on function public.barman_marinheiro() from public, anon;
grant execute on function public.barman_marinheiro() to authenticated;

-- ===== página de pagamento: pôr, trocar itens ou tirar o barman antes de pagar (só o servidor, depois de conferir o link) =====
create or replace function public.barman_pedido(pid bigint, p_barman uuid, p_itens jsonb default '[]'::jsonb)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare p public.pedidos; b public.barmans;
begin
  if coalesce(auth.role(), '') <> 'service_role' and current_user not in ('postgres', 'service_role') then raise exception 'Sem acesso'; end if;
  select * into p from public.pedidos where id = pid for update;
  if p.id is null then return jsonb_build_object('erro', 'pedido'); end if;
  if p.status <> 'pendente' then return jsonb_build_object('erro', 'status'); end if;
  if p.comprovante_em is not null
     or exists (select 1 from public.pagamentos_pp x where x.pedido = pid and (x.pago_em is not null or x.captura is not null or x.order_id is not null))
     or exists (select 1 from public.pagamentos_asaas a where a.pedido = pid and a.pago_em is not null) then return jsonb_build_object('erro', 'pago'); end if;
  if exists (select 1 from public.anotacoes a where a.bloqueio_id = p.bloqueio_id and a.grupo is not null) then return jsonb_build_object('erro', 'grupo'); end if;
  if p_barman is not null then
    select * into b from public.barmans where id = p_barman;
    if b.id is null or not b.ativo or b.oculto or b.diaria is null then return jsonb_build_object('erro', 'indisponivel'); end if;
    -- servidor não é administrador: as regras de diária completa e 24 h valem aqui também
    if coalesce(p.horario, '') <> 'dia' then return jsonb_build_object('erro', 'so_dia'); end if;
    if public.barman_tarde(p.data, p.horario, p.hora_ini::text) then return jsonb_build_object('erro', 'tarde'); end if;
  end if;
  if p.barman is not distinct from p_barman and (p_barman is null or coalesce(p_itens, '[]'::jsonb) = (
       select coalesce(jsonb_agg(jsonb_build_object('id', x->'id', 'qtd', x->'qtd')), '[]'::jsonb) from jsonb_array_elements(coalesce(p.barman_itens, '[]'::jsonb)) x)) then
    return jsonb_build_object('ok', true, 'valor', p.barman_valor);
  end if;
  begin
    perform set_config('app.barman_ok', '1', true);
    update public.pedidos set barman = p_barman, barman_itens = case when p_barman is null then null else coalesce(p_itens, '[]'::jsonb) end, atualizado_em = now()
     where id = pid returning * into p;
    perform set_config('app.barman_ok', '', true);
  exception when raise_exception then
    perform set_config('app.barman_ok', '', true);
    return jsonb_build_object('erro', case when sqlerrm like 'BARMAN_LOTACAO%' then 'lotacao' when sqlerrm like 'BARMAN_OCUPADO%' then 'ocupado'
      when sqlerrm like 'BARMAN_TARDE%' then 'tarde' when sqlerrm like 'BARMAN_SO_DIA%' then 'so_dia' when sqlerrm like 'BARMAN_ITENS%' then 'itens' else 'indisponivel' end);
  end;
  return jsonb_build_object('ok', true, 'valor', p.barman_valor);
end $$;
revoke all on function public.barman_pedido(bigint, uuid, jsonb) from public, anon, authenticated;
grant execute on function public.barman_pedido(bigint, uuid, jsonb) to service_role;

-- logo e fotos da empresa no bucket das lanchas: pasta barman-<id> (só ela ou o administrador envia)
create or replace function public.pode_editar_jetski_pasta(pasta text)
returns boolean language sql stable security definer set search_path to 'public' as $$
  select case
    when pasta ~ '^jetski-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then public.pode_jetski(substr(pasta, 8)::uuid)
    when pasta ~ '^fotografo-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then public.pode_fotografo(substr(pasta, 11)::uuid)
    when pasta ~ '^barman-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then public.pode_barman(substr(pasta, 8)::uuid)
    else false end
$$;

-- ===== o barman entra em tudo que soma o valor pago online (sinal + jetski + fotógrafo + kits de pesca) =====
do $do$
declare fn text; f text; g text;
begin
  foreach fn in array array['public.valor_online(public.pedidos)', 'public._convite_pagar(uuid,uuid)', 'public.ativar_conta_cliente(bigint,text)',
                            'public.conversao_paypal()', 'public.dono_aprovar(uuid)', 'public.liberar_sinal(bigint,numeric)',
                            'public.mb_libera_sinal_sozinho()', 'public.alterar_pedido(bigint,text,text,text,numeric,numeric)',
                            'public.trocar_horario_pedido(bigint,text)'] loop
    begin
      f := pg_get_functiondef(fn::regprocedure);
    exception when others then raise exception 'barman: função % não encontrada (%)', fn, sqlerrm;
    end;
    if position('barman_valor' in f) > 0 then continue; end if; -- já trocada
    g := f;
    g := replace(g, 'coalesce(p.pesca_valor,0)', 'coalesce(p.pesca_valor,0) + coalesce(p.barman_valor,0)');
    g := replace(g, 'coalesce(p.pesca_valor, 0)', 'coalesce(p.pesca_valor, 0) + coalesce(p.barman_valor, 0)');
    g := replace(g, 'coalesce(pd.pesca_valor, 0)', 'coalesce(pd.pesca_valor, 0) + coalesce(pd.barman_valor, 0)');
    g := replace(g, 'coalesce(new.pesca_valor, 0)', 'coalesce(new.pesca_valor, 0) + coalesce(new.barman_valor, 0)');
    g := replace(g, 'coalesce(pesca_valor, 0) into ok, jn', 'coalesce(pesca_valor, 0) + coalesce(barman_valor, 0) into ok, jn');
    g := replace(g, 'fotografo_valor, pesca_valor into pd', 'fotografo_valor, pesca_valor, barman_valor into pd');
    g := replace(g, 'fotografo_valor, pesca_valor, cliente into pd', 'fotografo_valor, pesca_valor, barman_valor, cliente into pd');
    if g = f then raise exception 'barman: nada para trocar em %', fn; end if;
    execute g;
  end loop;
end $do$;

-- trocas pontuais (mesmo método do fotógrafo: se não achar o trecho, para tudo)
create or replace function public._barman_troca(fn text, de text, para text)
returns void language plpgsql set search_path to 'public' as $$
declare d text;
begin
  d := pg_get_functiondef(fn::regprocedure);
  if position(para in d) > 0 then return; end if; -- já trocado
  if position(de in d) = 0 then raise exception 'barman: trecho não achado em %: %', fn, left(de, 80); end if;
  execute replace(d, de, para);
end $$;
do $$ begin
  -- fotógrafo: com barman no pedido, são dois lugares a menos
  perform public._barman_troca('public.tg_pedido_fotografo()', 'if cap is not null and coalesce(new.pessoas, 0) + 1 > cap then',
    'if cap is not null and coalesce(new.pessoas, 0) + 1 + (case when new.barman is not null then 1 else 0 end) > cap then');
  -- crédito: o barman ainda não pago volta para o cliente junto com o sinal
  perform public._barman_troca('public.virar_credito(bigint,date,numeric)',
    'and p.fotografo_valor > 0 and p.fotografo_repasse is null), 0));',
    'and p.fotografo_valor > 0 and p.fotografo_repasse is null), 0) + coalesce((select sum(p.barman_valor) from public.pedidos p where p.bloqueio_id = bid and p.status in (''aprovado'', ''pendente'') and p.barman_valor > 0 and p.barman_repasse is null), 0));');
  -- cliente muda a data sozinho na página de pagamento: com barman, quem muda é o atendimento
  perform public._barman_troca('public._cliente_muda_bloqueio(pedidos)', 'or p.fotografo is not null', 'or p.fotografo is not null or p.barman is not null');
  -- vaga na hora de pagar (prazo vencido): a empresa lotou nesse meio tempo
  perform public._barman_troca('public.pp_vaga(bigint,boolean)', 'jetski_cortesia, fotografo into p from pedidos where id = pid;', 'jetski_cortesia, fotografo, barman into p from pedidos where id = pid;');
  perform public._barman_troca('public.pp_vaga(bigint,boolean)', '  if exists (select 1 from pedidos o join pagamentos_asaas a on a.pedido = o.id',
    $q$  if p.barman is not null
     and not exists (select 1 from barman_dias d where d.pedido_id = pid and d.removido_em is null)
     and (not exists (select 1 from barmans x where x.id = p.barman and x.ativo)
          or public.barman_livre(p.barman, p.data, pid) is null) then
    return 'barman';
  end if;
  if exists (select 1 from pedidos o join pagamentos_asaas a on a.pedido = o.id$q$);
end $$;
drop function if exists public._barman_troca(text, text, text);

-- registro de auditoria (mesma função dos pedidos)
do $$ begin
  if exists (select 1 from pg_proc where proname = '_auditar' and pronamespace = 'public'::regnamespace) then
    execute 'create or replace trigger zz_auditar after insert or update or delete on public.barmans for each row execute function public._auditar()';
    execute 'create or replace trigger zz_auditar after insert or update or delete on public.barman_bebidas for each row execute function public._auditar()';
    execute 'create or replace trigger zz_auditar after insert or update or delete on public.barman_dias for each row execute function public._auditar()';
  end if;
end $$;
