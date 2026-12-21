-- publicar: auto
-- Kits do barman (Rodrigo 21/12, combinado com a Cocktail Dreams).
-- * O cliente contrata SÓ A DIÁRIA (leva as frutas e bebidas) ou a diária + um ou mais KITS (ex.: Moscow Mule).
-- * Cada kit tem os seus itens (garrafa de vodka, frutas, insumos). O cliente escolhe a QUANTIDADE de cada item, nunca por número
--   de pessoas. Está incluso só o que ele marcou: se acabar, acabou; se sobrar, é dele.
-- * Só o barman: vale na diária completa e no passeio de 4 horas (manhã ou tarde). Com kit: só na diária completa.
--   Barman segue só nas lanchas com barman_ok (hoje, só a Miss Bardot; SQL de 20/12).
-- * O Duo Market segue à parte, sem ligação com o barman.
-- * Preço do item = líquido da empresa; a comissão da Búzios vai por cima (barman_valor), como na diária. O banco calcula tudo.
-- * O pedido continua gravando barman_itens = [{id, qtd}] (pagamento e repasse não mudam); o banco completa com o nome do kit.
-- Idempotente.

create table if not exists public.barman_kits (
  id bigint generated always as identity primary key,
  barman uuid not null references public.barmans(id) on delete cascade,
  nome text not null check (char_length(btrim(nome)) between 2 and 60),
  incluso text check (incluso is null or char_length(incluso) <= 200),  -- o que vai junto sem custo (gelo, copos...)
  ordem int not null default 0,
  ativo boolean not null default true,
  criado_em timestamptz not null default now()
);
create index if not exists barman_kits_barman on public.barman_kits (barman) where ativo;
alter table public.barman_kits enable row level security;
revoke all on public.barman_kits from anon, authenticated;
grant all on public.barman_kits to service_role;

alter table public.barman_bebidas add column if not exists kit bigint references public.barman_kits(id) on delete cascade;
alter table public.barman_bebidas add column if not exists padrao int not null default 1 check (padrao between 0 and 20); -- quantidade sugerida ao abrir o kit
create index if not exists barman_bebidas_kit on public.barman_bebidas (kit) where ativo;

-- ===== site: os itens vêm com o kit deles (item sem kit ou de kit tirado não aparece) =====
create or replace function public.barmans_site(p_data date default null::date, p_lancha text default null)
 returns jsonb language sql stable security definer set search_path to 'public' as $function$
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', b.id, 'nome', b.nome, 'foto', b.foto, 'fotos', b.fotos, 'bio', b.bio, 'instagram', b.instagram,
      'valor', public.barman_valor(b.diaria, b.comissao_pct),
      'livre', p_data is null or public.barman_livre(b.id, p_data) is not null,
      'itens', coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'nome', i.nome, 'detalhe', i.detalhe, 'valor', public.barman_valor(i.neto, b.comissao_pct),
                                                             'padrao', i.padrao, 'kit', k.id, 'kit_nome', k.nome, 'kit_incluso', k.incluso)
                                 order by k.ordem, k.id, i.ordem, i.id)
                           from public.barman_bebidas i join public.barman_kits k on k.id = i.kit and k.barman = b.id and k.ativo
                          where i.barman = b.id and i.ativo), '[]'::jsonb))
    order by public.barman_valor(b.diaria, b.comissao_pct), b.nome), '[]'::jsonb)
  from public.barmans b
  where b.ativo and not b.oculto and b.diaria is not null and b.foto is not null
    and (p_lancha is null or public.barman_lancha_ok(p_lancha))
$function$;
revoke all on function public.barmans_site(date, text) from public;
grant execute on function public.barmans_site(date, text) to anon, authenticated, service_role;

-- ===== horário: diária completa sempre; 4 horas (manhã ou tarde) só sem kit =====
create or replace function public.barman_horario_ok(p_horario text, p_itens jsonb)
returns boolean language sql immutable set search_path to 'public' as $$
  select coalesce(p_horario = 'dia' or (p_horario in ('manha', 'tarde')
    and (p_itens is null or p_itens in ('null'::jsonb, '[]'::jsonb))), false)
$$;
grant execute on function public.barman_horario_ok(text, jsonb) to anon, authenticated, service_role;

do $do$
declare d text;
begin
  d := pg_get_functiondef('public.tg_pedido_barman()'::regprocedure);
  if position('barman_horario_ok' in d) = 0 then
    if position('if coalesce(new.horario, '''') <> ''dia'' then' in d) = 0 then raise exception 'barman horário: trecho não achado em tg_pedido_barman'; end if;
    execute replace(d, 'if coalesce(new.horario, '''') <> ''dia'' then', 'if not public.barman_horario_ok(new.horario, new.barman_itens) then');
  end if;
  d := pg_get_functiondef('public.barman_pedido(bigint,uuid,jsonb)'::regprocedure);
  if position('barman_horario_ok' in d) = 0 then
    if position('if coalesce(p.horario, '''') <> ''dia'' then' in d) = 0 then raise exception 'barman horário: trecho não achado em barman_pedido'; end if;
    execute replace(d, 'if coalesce(p.horario, '''') <> ''dia'' then', 'if not public.barman_horario_ok(p.horario, p_itens) then');
  end if;
end $do$;
revoke all on function public.barman_pedido(bigint, uuid, jsonb) from public, anon, authenticated;
grant execute on function public.barman_pedido(bigint, uuid, jsonb) to service_role;

-- ===== pedido: só aceita item de kit ativo e guarda o nome do kit (troca pontual na versão que está no banco) =====
do $do$
declare d text := pg_get_functiondef('public.tg_pedido_barman()'::regprocedure);
  a1 text := 'select * into bb from public.barman_bebidas where id = (it->>''id'')::bigint and barman = b.id and ativo;';
  p1 text := 'select x.* into bb from public.barman_bebidas x join public.barman_kits k on k.id = x.kit and k.barman = b.id and k.ativo where x.id = (it->>''id'')::bigint and x.barman = b.id and x.ativo;';
  a2 text := 'jsonb_build_object(''id'', bb.id, ''nome'', bb.nome,';
  p2 text := 'jsonb_build_object(''id'', bb.id, ''kit'', bb.kit, ''kit_nome'', (select k.nome from public.barman_kits k where k.id = bb.kit), ''nome'', bb.nome,';
begin
  if position('barman_kits' in d) > 0 then return; end if; -- já trocada
  if position(a1 in d) = 0 or position(a2 in d) = 0 then raise exception 'barman kits: trecho não achado em tg_pedido_barman'; end if;
  execute replace(replace(d, a1, p1), a2, p2);
end $do$;
revoke all on function public.tg_pedido_barman() from public, anon, authenticated;

-- ===== painel: a própria empresa (ou o administrador) =====
create or replace function public.barman_kits_meus(p_barman uuid default null)
returns jsonb language sql stable security definer set search_path to 'public' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', k.id, 'nome', k.nome, 'incluso', k.incluso,
      'itens', coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'nome', i.nome, 'detalhe', i.detalhe, 'neto', i.neto, 'padrao', i.padrao) order by i.ordem, i.id)
                           from public.barman_bebidas i where i.kit = k.id and i.ativo), '[]'::jsonb)) order by k.ordem, k.id), '[]'::jsonb)
    from public.barman_kits k
   where k.barman = coalesce(p_barman, public._barman_meu()) and public.pode_barman(k.barman) and k.ativo
$$;
revoke all on function public.barman_kits_meus(uuid) from public, anon;
grant execute on function public.barman_kits_meus(uuid) to authenticated;

create or replace function public.barman_kit_salvar(p_id bigint, p_nome text, p_incluso text default null, p_ativo boolean default true, p_barman uuid default null)
returns bigint language plpgsql security definer set search_path to 'public' as $$
declare b uuid := coalesce(p_barman, public._barman_meu()); v bigint;
begin
  if b is null or not public.pode_barman(b) then raise exception 'SEM_PERMISSAO'; end if;
  if p_id is not null and not exists (select 1 from public.barman_kits where id = p_id and barman = b and ativo) then raise exception 'NAO_E_SEU'; end if;
  if not coalesce(p_ativo, true) then
    if p_id is null then raise exception 'NAO_E_SEU'; end if;
    update public.barman_kits set ativo = false where id = p_id;
    update public.barman_bebidas set ativo = false where kit = p_id and ativo;
    return p_id;
  end if;
  if char_length(btrim(coalesce(p_nome, ''))) not between 2 and 60 then raise exception 'NOME'; end if;
  if p_id is null then
    if (select count(*) from public.barman_kits where barman = b and ativo) >= 20 then raise exception 'KITS_DEMAIS'; end if;
    insert into public.barman_kits (barman, nome, incluso, ordem)
    values (b, btrim(p_nome), nullif(left(btrim(coalesce(p_incluso, '')), 200), ''), (select coalesce(max(ordem), 0) + 10 from public.barman_kits where barman = b))
    returning id into v;
    return v;
  end if;
  update public.barman_kits set nome = btrim(p_nome), incluso = nullif(left(btrim(coalesce(p_incluso, '')), 200), '') where id = p_id;
  return p_id;
end $$;
revoke all on function public.barman_kit_salvar(bigint, text, text, boolean, uuid) from public, anon;
grant execute on function public.barman_kit_salvar(bigint, text, text, boolean, uuid) to authenticated;

create or replace function public.barman_kit_item_salvar(p_id bigint, p_kit bigint, p_nome text, p_detalhe text, p_neto numeric, p_padrao int default 1, p_ativo boolean default true)
returns bigint language plpgsql security definer set search_path to 'public' as $$
declare b uuid; v bigint;
begin
  select barman into b from public.barman_kits where id = p_kit and ativo;
  if b is null or not public.pode_barman(b) then raise exception 'SEM_PERMISSAO'; end if;
  if p_id is not null and not exists (select 1 from public.barman_bebidas where id = p_id and kit = p_kit and ativo) then raise exception 'NAO_E_SEU'; end if;
  if not coalesce(p_ativo, true) then
    if p_id is null then raise exception 'NAO_E_SEU'; end if;
    update public.barman_bebidas set ativo = false where id = p_id; return p_id;
  end if;
  if char_length(btrim(coalesce(p_nome, ''))) not between 2 and 60 then raise exception 'NOME'; end if;
  if p_neto is null or p_neto < 1 or p_neto > 5000 then raise exception 'PRECO'; end if;
  if coalesce(p_padrao, 1) not between 0 and 20 then raise exception 'QTD'; end if;
  if p_id is null then
    if (select count(*) from public.barman_bebidas where kit = p_kit and ativo) >= 15 then raise exception 'ITENS_DEMAIS'; end if;
    insert into public.barman_bebidas (barman, kit, nome, detalhe, neto, padrao, ordem)
    values (b, p_kit, btrim(p_nome), nullif(left(btrim(coalesce(p_detalhe, '')), 60), ''), round(p_neto, 2), coalesce(p_padrao, 1),
            (select coalesce(max(ordem), 0) + 10 from public.barman_bebidas where kit = p_kit))
    returning id into v;
    return v;
  end if;
  update public.barman_bebidas set nome = btrim(p_nome), detalhe = nullif(left(btrim(coalesce(p_detalhe, '')), 60), ''), neto = round(p_neto, 2), padrao = coalesce(p_padrao, 1)
   where id = p_id;
  return p_id;
end $$;
revoke all on function public.barman_kit_item_salvar(bigint, bigint, text, text, numeric, int, boolean) from public, anon;
grant execute on function public.barman_kit_item_salvar(bigint, bigint, text, text, numeric, int, boolean) to authenticated;

do $$ begin
  if exists (select 1 from pg_proc where proname = '_auditar' and pronamespace = 'public'::regnamespace) then
    execute 'create or replace trigger zz_auditar after insert or update or delete on public.barman_kits for each row execute function public._auditar()';
  end if;
end $$;

notify pgrst, 'reload schema';
