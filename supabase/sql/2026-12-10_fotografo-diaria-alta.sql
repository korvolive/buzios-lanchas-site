-- publicar: auto
-- Diária do fotógrafo por temporada (Rodrigo 2026-12-10): diária normal (baixa e média) + diária na alta, opcional.
-- A alta segue a mesma regra das lanchas (public._epoca: alta e Réveillon/Carnaval; desde 10/12 a alta começa no sábado entre 16 e 22/12).
-- Alta em branco = vale a normal. O pedido guarda o valor da data do passeio (tg_pedido_fotografo). Idempotente.

alter table public.fotografos add column if not exists diaria_alta numeric;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'fotografos_diaria_alta_faixa') then
    alter table public.fotografos add constraint fotografos_diaria_alta_faixa check (diaria_alta is null or (diaria_alta >= 300 and diaria_alta <= 800));
  end if;
end $$;

-- diária que vale numa data (sem data: a normal)
create or replace function public.fotografo_diaria(p_id uuid, d date)
returns numeric language sql stable security definer set search_path to 'public' as $$
  select case when d is not null and f.diaria_alta > 0 and public._epoca(d) in ('alta', 'reveillon') then f.diaria_alta else f.diaria end
    from public.fotografos f where f.id = p_id
$$;
revoke all on function public.fotografo_diaria(uuid, date) from public, anon;
grant execute on function public.fotografo_diaria(uuid, date) to authenticated, service_role;

-- site: preço já com a diária da data escolhida
create or replace function public.fotografos_site(p_data date default null)
returns jsonb language sql stable security definer set search_path to 'public' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', f.id, 'nome', f.nome, 'foto', f.foto, 'fotos', f.fotos, 'videos', f.videos, 'bio', f.bio, 'qtd_fotos', f.qtd_fotos, 'qtd_videos', f.qtd_videos, 'drone', f.drone, 'prazo', f.prazo, 'obs', f.obs,
      'empresa', f.empresa,
      'valor', public.fotografo_valor(x.d, 15),
      'valor_x', public.fotografo_valor_x(x.d, 30),
      'livre', p_data is null or public.fotografo_livre(f.id, p_data) is not null)
    order by x.d, f.nome), '[]'::jsonb)
  from public.fotografos f
  cross join lateral (select case when p_data is not null and f.diaria_alta > 0 and public._epoca(p_data) in ('alta', 'reveillon') then f.diaria_alta else f.diaria end as d) x
  where f.ativo and not f.oculto and f.diaria is not null and f.foto is not null
    and jsonb_array_length(f.fotos) + jsonb_array_length(f.videos) >= 2
    and f.prazo is not null and coalesce(f.qtd_fotos, 0) + coalesce(f.qtd_videos, 0) >= 1
$$;
revoke all on function public.fotografos_site(date) from public;
grant execute on function public.fotografos_site(date) to anon, authenticated, service_role;

do $$
declare d text; a text;
begin
  -- fotografo_salvar: aceita diaria_alta (300 a 800, ou vazio)
  d := pg_get_functiondef('public.fotografo_salvar(jsonb)'::regprocedure);
  if position('diaria_alta' in d) = 0 then
    a := '  if p ? ''qtd_fotos'' then';
    if position(a in d) = 0 then raise exception 'diaria_alta: trecho do salvar não achado'; end if;
    d := replace(d, a, '  if p ? ''diaria_alta'' then
    d := nullif(p->>''diaria_alta'', '''')::numeric;
    if d is not null and (d < 300 or d > 800) then raise exception ''DIARIA''; end if;
    v.diaria_alta := round(d);
  end if;
' || a);
    a := 'diaria = v.diaria,';
    if position(a in d) = 0 then raise exception 'diaria_alta: update do salvar não achado'; end if;
    d := replace(d, a, 'diaria = v.diaria, diaria_alta = v.diaria_alta,');
    execute d;
  end if;
  -- tg_pedido_fotografo: líquido = diária da data do passeio
  d := pg_get_functiondef('public.tg_pedido_fotografo()'::regprocedure);
  if position('fotografo_diaria' in d) = 0 then
    a := 'new.fotografo_neto := f.diaria; new.fotografo_pct := f.comissao_pct; new.fotografo_valor := public.fotografo_valor(f.diaria, f.comissao_pct);';
    if position(a in d) = 0 then raise exception 'diaria_alta: trecho do pedido não achado'; end if;
    d := replace(d, a, 'new.fotografo_neto := public.fotografo_diaria(f.id, new.data); new.fotografo_pct := f.comissao_pct; new.fotografo_valor := public.fotografo_valor(new.fotografo_neto, f.comissao_pct);');
    execute d;
  end if;
  -- tg_pedido_foto_urgente: pedido urgente com a diária da data
  d := pg_get_functiondef('public.tg_pedido_foto_urgente()'::regprocedure);
  if position('fotografo_diaria' in d) = 0 then
    a := 'values (new.id, f.id, coalesce(new.foto_urgente_uso, false), f.diaria,';
    if position(a in d) = 0 then raise exception 'diaria_alta: trecho do urgente não achado'; end if;
    d := replace(d, a, 'values (new.id, f.id, coalesce(new.foto_urgente_uso, false), public.fotografo_diaria(f.id, new.data),');
    d := replace(d, 'public.fotografo_valor(f.diaria, 15)', 'public.fotografo_valor(public.fotografo_diaria(f.id, new.data), 15)');
    d := replace(d, 'public.fotografo_valor_x(f.diaria, 30)', 'public.fotografo_valor_x(public.fotografo_diaria(f.id, new.data), 30)');
    execute d;
  end if;
end $$;
