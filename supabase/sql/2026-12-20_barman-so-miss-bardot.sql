-- publicar: auto
-- Barman só em lancha grande (Rodrigo 2026-12-20): por enquanto só na Miss Bardot.
-- Cada lancha tem lanchas.barman_ok (padrão: não). Fotógrafo e Duo Market continuam em todas.
-- Para liberar outra lancha: update public.lanchas set barman_ok = true where slug = '<slug>';

alter table public.lanchas add column if not exists barman_ok boolean not null default false;
update public.lanchas set barman_ok = true where slug = 'miss-bardot' and not barman_ok;

create or replace function public.barman_lancha_ok(p_lancha text)
 returns boolean
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select coalesce((select l.barman_ok from public.lanchas l where l.slug = p_lancha), false)
$function$;
revoke all on function public.barman_lancha_ok(text) from public;
grant execute on function public.barman_lancha_ok(text) to anon, authenticated, service_role;

-- lista do site e do /pagar/: com p_lancha, só devolve empresas se a lancha aceita barman
drop function if exists public.barmans_site(date);
create or replace function public.barmans_site(p_data date default null::date, p_lancha text default null)
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public'
as $function$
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
    and (p_lancha is null or public.barman_lancha_ok(p_lancha))
$function$;
revoke all on function public.barmans_site(date, text) from public;
grant execute on function public.barmans_site(date, text) to anon, authenticated, service_role;

-- o banco recusa barman em lancha que não aceita (o administrador pode)
create or replace function public.tg_pedido_barman_lancha()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
begin
  if new.barman is not null and not public.e_admin() and not public.barman_lancha_ok(new.lancha)
     and (tg_op = 'INSERT' or new.barman is distinct from old.barman or new.lancha is distinct from old.lancha) then
    raise exception 'BARMAN_LANCHA';
  end if;
  return new;
end
$function$;
drop trigger if exists pedido_barman_lancha on public.pedidos;
create trigger pedido_barman_lancha before insert or update of barman, lancha on public.pedidos
  for each row execute function public.tg_pedido_barman_lancha();

notify pgrst, 'reload schema';
