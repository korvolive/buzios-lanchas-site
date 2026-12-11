-- publicar: auto
-- Rodrigo 2026-12-11: o desconto do 1º passeio de quem entra pelo QR Code / link com "Dá desconto pelo QR Code" ligado
-- deixa de ser porcentagem (era desc_pct, 5% na maioria) e vira R$ 50 fixos, em qualquer lancha.
-- - Continua saindo da comissão da Búzios: na lancha de dono, nunca passa da parte da Búzios (dono intacto); sem parte da Búzios, sem desconto.
-- - A comissão do vendedor continua calculada sobre a tabela (não muda).
-- - Nova coluna vendedores.desc_valor (R$). Preenchida = valor fixo; vazia (null) = regra antiga em % (desc_pct).
--   Todos ficam com R$ 50, menos GAIA130 (Mala de Aventuras) e OSEUCLUBE (O Seu Clube), que davam 10% e ficam como estão
--   até o Rodrigo decidir (perguntado no thread). Vendedor novo nasce com R$ 50.
-- - Painel: o administrador troca o valor em R$ por vendedor (definir_desc_valor, de R$ 0 a R$ 500).
-- - Site/painel recebem desconto_valor em vendedor_publico e meu_vendedor.
-- Idempotente.

alter table public.vendedores add column if not exists desc_valor numeric;
alter table public.vendedores alter column desc_valor set default 50;

do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'vendedores_desc_valor_faixa') then
    alter table public.vendedores add constraint vendedores_desc_valor_faixa check (desc_valor is null or (desc_valor >= 0 and desc_valor <= 500));
  end if;
end $$;

-- só na primeira vez (antes de existir qualquer valor): todos R$ 50, menos os dois de 10%
update public.vendedores set desc_valor = 50
 where desc_valor is null and codigo not in ('GAIA130', 'OSEUCLUBE')
   and not exists (select 1 from public.vendedores x where x.desc_valor is not null and x.desc_valor <> 50);

-- desconto do 1º passeio: valor fixo (valor > 0) ou % (regra antiga, valor null)
create or replace function public._desc_parceiro(l text, d date, h text, tb numeric, pct numeric, valor numeric)
 returns numeric
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
declare nt numeric; q numeric;
begin
  if not (tb > 0) then return 0; end if;
  if valor is not null then
    q := round(greatest(valor, 0));                              -- R$ fixo (Rodrigo 2026-12-11)
  else
    q := round(tb * greatest(coalesce(pct, 0), 0) / 100);        -- regra antiga em %
  end if;
  if not (q > 0) then return 0; end if;
  if not exists (select 1 from public.donos o where o.lancha = l) then
    return least(q, tb);                                         -- lancha da Búzios: tudo é comissão da Búzios
  end if;
  nt := public.preco_neto_tabela(l, d, h);
  if not (nt > 0) or nt >= tb then return 0; end if;             -- sem comissão da Búzios: sem desconto
  return least(q, tb - nt);                                      -- nunca passa da parte da Búzios (dono intacto)
end $function$;
revoke all on function public._desc_parceiro(text, date, text, numeric, numeric, numeric) from public, anon, authenticated;
grant execute on function public._desc_parceiro(text, date, text, numeric, numeric, numeric) to service_role;

-- a versão antiga (só %) continua existindo para quem ainda a chamar
create or replace function public._desc_parceiro(l text, d date, h text, tb numeric, pct numeric)
 returns numeric
 language sql
 stable security definer
 set search_path to 'public'
as $function$ select public._desc_parceiro(l, d, h, tb, pct, null::numeric) $function$;

-- pedido_vendedor e _preco_vendedor: passam o valor fixo do vendedor (troca só a chamada, o resto fica igual ao que está no ar)
do $$
declare s text; n text;
begin
  s := pg_get_functiondef('public.pedido_vendedor()'::regprocedure);
  if position('v.desc_valor' in s) = 0 then
    n := replace(s, 'tb, v.desc_pct)', 'tb, v.desc_pct, v.desc_valor)');
    if n = s then raise exception 'pedido_vendedor: chamada do desconto não encontrada'; end if;
    execute n;
  end if;
  s := pg_get_functiondef('public._preco_vendedor(uuid, text, date, text)'::regprocedure);
  if position('v.desc_valor' in s) = 0 then
    n := replace(s, 'tab, v.desc_pct)', 'tab, v.desc_pct, v.desc_valor)');
    if n = s then raise exception '_preco_vendedor: chamada do desconto não encontrada'; end if;
    execute n;
  end if;
end $$;

-- ligar o desconto pelo QR: vendedor sem desconto configurado ganha R$ 50
create or replace function public.definir_desconto_qr(uid uuid, sim boolean)
 returns boolean
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
begin
  if not e_admin() then raise exception 'Só o administrador'; end if;
  if not exists (select 1 from vendedores where user_id = uid) then raise exception 'Não é vendedor'; end if;
  update vendedores set parceiro = coalesce(sim, false),
         desc_valor = case when coalesce(sim, false) and desc_valor is null and not (coalesce(desc_pct, 0) > 0) then 50 else desc_valor end
   where user_id = uid;
  return coalesce(sim, false);
end $function$;

-- administrador troca o desconto em R$ (0 = sem desconto)
create or replace function public.definir_desc_valor(uid uuid, valor numeric)
 returns numeric
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare pa boolean; v numeric := round(coalesce(valor, -1));
begin
  if not e_admin() then raise exception 'Só o administrador'; end if;
  select parceiro into pa from vendedores where user_id = uid;
  if not found or not coalesce(pa, false) then raise exception 'Desconto pelo QR Code desligado'; end if;
  if v < 0 or v > 500 then raise exception 'O desconto vai de R$ 0 a R$ 500'; end if;
  update vendedores set desc_valor = v where user_id = uid;
  return v;
end $function$;
revoke all on function public.definir_desc_valor(uuid, numeric) from public, anon;
grant execute on function public.definir_desc_valor(uuid, numeric) to authenticated, service_role;

-- trocar o % (regra antiga) volta o vendedor para porcentagem
create or replace function public.definir_desc_parceiro(uid uuid, pct numeric)
 returns numeric
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare pa boolean; p numeric := round(coalesce(pct, 0), 1);
begin
  if not e_admin() then raise exception 'Só o administrador'; end if;
  select parceiro into pa from vendedores where user_id = uid;
  if not found or not coalesce(pa, false) then raise exception 'Não é parceiro'; end if;
  if p < 0 or p > 10 then raise exception 'O desconto vai de 0 a 10%%'; end if;
  update vendedores set desc_pct = p, desc_valor = null where user_id = uid;
  return p;
end $function$;

-- site e painel: desconto em % (só regra antiga) + desconto_valor em R$
drop function if exists public.vendedor_publico(text);
create function public.vendedor_publico(cod text)
 returns table(codigo text, nome text, teto numeric, pcts jsonb, telefone text, proprias text[], parceiro boolean, empresa text, desconto numeric, desconto_valor numeric)
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select v.codigo, split_part(coalesce(p.nome, c.nome, f.nome, (select m.nome from marinheiros m where m.user_id = v.user_id limit 1), ''), ' ', 1), v.teto_pct, v.pcts,
    coalesce(p.telefone, c.whatsapp, f.telefone, (select m.telefone from marinheiros m where m.user_id = v.user_id and m.telefone is not null limit 1)),
    coalesce((select array_agg(d.lancha) from donos d where d.user_id = v.user_id), '{}'), v.parceiro, v.empresa,
    case when v.parceiro and v.desc_valor is null then coalesce(v.desc_pct, 0) else 0 end,
    case when v.parceiro then coalesce(v.desc_valor, 0) else 0 end
  from vendedores v left join clientes c on c.user_id = v.user_id left join perfis p on p.user_id = v.user_id left join freelancers f on f.user_id = v.user_id
  where v.user_id = public._vendedor_por_codigo(cod) and v.ativo;
$function$;
grant execute on function public.vendedor_publico(text) to anon, authenticated, service_role;

drop function if exists public.meu_vendedor();
create function public.meu_vendedor()
 returns table(codigo text, teto numeric, pcts jsonb, proprias text[], parceiro boolean, desconto numeric, desconto_valor numeric)
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select codigo, teto_pct, pcts, coalesce((select array_agg(d.lancha) from donos d where d.user_id = auth.uid()), '{}'), parceiro,
         case when parceiro then (case when desc_valor is null then coalesce(desc_pct, 0) else 0 end) end,
         case when parceiro then coalesce(desc_valor, 0) end
  from vendedores where user_id = auth.uid() and ativo;
$function$;
revoke all on function public.meu_vendedor() from public, anon;
grant execute on function public.meu_vendedor() to authenticated, service_role;
