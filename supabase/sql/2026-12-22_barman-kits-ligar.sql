-- publicar: auto
-- Kits do barman (Rodrigo 21/12): até 7 kits por empresa, cada um liga e desliga ("No site") sem perder o que foi montado.
-- Kit novo nasce desligado e só liga com pelo menos um item. Editam só a própria empresa ou o administrador (pode_barman).
-- Depende de 2026-12-21_barman-kits.sql. Idempotente.
alter table public.barman_kits add column if not exists no_site boolean not null default false;

do $do$
declare r record; d text;
begin
  for r in select * from (values
    ('public.barmans_site(date,text)', 'and k.barman = b.id and k.ativo', 'and k.barman = b.id and k.ativo and k.no_site'),
    ('public.tg_pedido_barman()', 'and k.barman = b.id and k.ativo', 'and k.barman = b.id and k.ativo and k.no_site'),
    ('public.barman_kits_meus(uuid)', '''nome'', k.nome, ''incluso''', '''nome'', k.nome, ''no_site'', k.no_site, ''incluso'''),
    ('public.barman_kit_salvar(bigint,text,text,boolean,uuid)', 'and ativo) >= 20 then', 'and ativo) >= 7 then'),
    ('public.barman_kit_salvar(bigint,text,text,boolean,uuid)', 'v bigint;' || chr(10) || 'begin', 'v bigint;' || chr(10) || 'begin' || chr(10) || '  perform 1 from public.barmans where id = b for update; -- um de cada vez: o limite de kits vale'),
    ('public.barman_kit_item_salvar(bigint,bigint,text,text,numeric,integer,boolean)', 'update public.barman_bebidas set ativo = false where id = p_id; return p_id;',
     'update public.barman_bebidas set ativo = false where id = p_id;
    if not exists (select 1 from public.barman_bebidas where kit = p_kit and ativo) then update public.barman_kits set no_site = false where id = p_kit; end if; -- sem item, desliga
    return p_id;')
  ) t(fn, de, para) loop
    d := pg_get_functiondef(r.fn::regprocedure);
    if position(r.para in d) > 0 then continue; end if;
    if position(r.de in d) = 0 then raise exception 'barman kits ligar: trecho não achado em %: %', r.fn, left(r.de, 60); end if;
    execute replace(d, r.de, r.para);
  end loop;
end $do$;
revoke all on function public.tg_pedido_barman() from public, anon, authenticated;

create or replace function public.barman_kit_ligar(p_id bigint, p_ligado boolean)
returns boolean language plpgsql security definer set search_path to 'public' as $$
declare b uuid;
begin
  select barman into b from public.barman_kits where id = p_id and ativo;
  if b is null or not public.pode_barman(b) then raise exception 'SEM_PERMISSAO'; end if;
  if coalesce(p_ligado, false) and not exists (select 1 from public.barman_bebidas where kit = p_id and ativo) then raise exception 'KIT_VAZIO'; end if;
  update public.barman_kits set no_site = coalesce(p_ligado, false) where id = p_id;
  return coalesce(p_ligado, false);
end $$;
revoke all on function public.barman_kit_ligar(bigint, boolean) from public, anon;
grant execute on function public.barman_kit_ligar(bigint, boolean) to authenticated;
notify pgrst, 'reload schema';
