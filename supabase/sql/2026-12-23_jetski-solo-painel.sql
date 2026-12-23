-- publicar: auto
-- Painel do jet ski (Rodrigo 23/12/2026): o dono preenche só 30 min e 1 h, com instrutor e pilotando sozinho.
-- O valor de "sozinho" é da empresa (o mesmo para todos os jet skis). Estas duas funções deixam o dono da
-- Búzios Jet Ski (e o administrador) ler e salvar esse valor pelo painel. A comissão do cliente vai por cima (jetski_valor).
-- Idempotente.

create or replace function public.jetski_solo_tabela()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare e public.jetski_empresa;
begin
  if auth.uid() is null then raise exception 'SEM_LOGIN'; end if;
  select * into e from public.jetski_empresa order by id limit 1;
  if e.id is null then return '{}'::jsonb; end if;
  if not public.e_admin() and e.dono is distinct from auth.uid() then raise exception 'SEM_PERMISSAO'; end if;
  return coalesce(e.solo, '{}'::jsonb);
end $$;
revoke all on function public.jetski_solo_tabela() from public, anon, authenticated;
grant execute on function public.jetski_solo_tabela() to authenticated, service_role;

-- p_30 / p_60: neto do dono para pilotar sozinho; vazio (null) ou 0 = não vende "sozinho" naquele tempo
create or replace function public.jetski_solo_salvar(p_30 numeric, p_60 numeric)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare e public.jetski_empresa; s jsonb := '{}'::jsonb;
begin
  if auth.uid() is null then raise exception 'SEM_LOGIN'; end if;
  select * into e from public.jetski_empresa order by id limit 1 for update;
  if e.id is null then raise exception 'SEM_EMPRESA'; end if;
  if not public.e_admin() and e.dono is distinct from auth.uid() then raise exception 'SEM_PERMISSAO'; end if;
  if coalesce(p_30, 0) < 0 or coalesce(p_60, 0) < 0 or coalesce(p_30, 0) > 20000 or coalesce(p_60, 0) > 20000 then raise exception 'PRECOS'; end if;
  -- 1 h nunca mais cara por minuto que 30 min
  if coalesce(p_30, 0) > 0 and coalesce(p_60, 0) > 2 * p_30 then raise exception 'PRECO_SOBE:30-60'; end if;
  if coalesce(p_30, 0) > 0 then s := s || jsonb_build_object('30', round(p_30)); end if;
  if coalesce(p_60, 0) > 0 then s := s || jsonb_build_object('60', round(p_60)); end if;
  update public.jetski_empresa set solo = s, atualizado_em = now() where id = e.id;
  return s;
end $$;
revoke all on function public.jetski_solo_salvar(numeric, numeric) from public, anon, authenticated;
grant execute on function public.jetski_solo_salvar(numeric, numeric) to authenticated, service_role;
