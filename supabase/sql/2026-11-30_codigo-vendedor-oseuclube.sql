-- publicar: auto
-- Rodrigo 30/11: o link do parceiro novo "O Seu Clube" (Ricardo) passa a usar o nome da empresa: ?v=OSEUCLUBE (era RICARDO303).
-- O código antigo continua funcionando: vendedor_codigos guarda os códigos antigos de cada vendedor e agora o site
-- (vendedor_publico) e o pedido (pedido_vendedor) aceitam um código antigo e usam o vendedor dono dele.
-- QR, arte de story e links do app saem do código atual, então mudam sozinhos. Idempotente.

-- código atual ou antigo -> vendedor (o atual sempre ganha)
create or replace function public._vendedor_por_codigo(cod text)
returns uuid language sql stable security definer set search_path to 'public' as $$
  select coalesce((select v.user_id from public.vendedores v where v.codigo = upper(btrim(cod))),
                  (select vc.user_id from public.vendedor_codigos vc where vc.codigo = upper(btrim(cod))))
$$;
revoke all on function public._vendedor_por_codigo(text) from public, anon, authenticated;

-- troca do código (só se ainda for o antigo e o novo estiver livre)
insert into public.vendedor_codigos (codigo, user_id) values ('RICARDO303', '993f9c5b-ae29-45fc-afcf-75200605ac95') on conflict do nothing;
update public.vendedores set codigo = 'OSEUCLUBE'
 where user_id = '993f9c5b-ae29-45fc-afcf-75200605ac95' and codigo = 'RICARDO303'
   and not exists (select 1 from public.vendedores x where x.codigo = 'OSEUCLUBE');
insert into public.vendedor_codigos (codigo, user_id)
  select 'OSEUCLUBE', user_id from public.vendedores where user_id = '993f9c5b-ae29-45fc-afcf-75200605ac95' and codigo = 'OSEUCLUBE'
  on conflict do nothing;

-- site e pedido aceitam código antigo
do $do$
declare r record; f text; g text;
begin
  for r in select p.oid from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname in ('vendedor_publico', 'pedido_vendedor') loop
    f := pg_get_functiondef(r.oid);
    g := replace(f, 'where v.codigo = upper(btrim(cod)) and v.ativo;', 'where v.user_id = public._vendedor_por_codigo(cod) and v.ativo;');
    g := replace(g, 'select * into v from vendedores where codigo = upper(btrim(new.vendedor_cod)) and ativo;',
                    'select * into v from vendedores where user_id = public._vendedor_por_codigo(new.vendedor_cod) and ativo;');
    if g <> f then execute g; end if;
  end loop;
end
$do$;
