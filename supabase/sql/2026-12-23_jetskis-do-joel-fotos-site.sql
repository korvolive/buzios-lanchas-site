-- publicar: auto
-- Rodrigo 23/12: fotos dos 4 jet skis do Joel. Elas vão com o site (img/jetski/jetski-<id>/), porque o Storage só aceita envio
-- do dono ou do admin pelo painel. jetski_salvar passa a aceitar também essas fotos do próprio site (mesma pasta por jet ski),
-- para o Joel continuar editando, trocando a ordem e enquadrando no painel (fotos novas continuam indo para o Storage).
create or replace function public.jetski_salvar(p jsonb)
 returns uuid
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare v_id uuid := nullif(p->>'id','')::uuid; v public.jetskis; adm boolean := public.e_admin();
  k text; val text; fotos jsonb; mm int;
begin
  if auth.uid() is null then raise exception 'SEM_LOGIN'; end if;
  if v_id is null then
    if not adm then raise exception 'SO_ADMIN'; end if;
    insert into public.jetskis(nome) values (left(coalesce(nullif(trim(p->>'nome'),''),'Jet ski'),60)) returning id into v_id;
  elsif not public.pode_jetski(v_id) then raise exception 'SEM_PERMISSAO';
  end if;
  select * into v from public.jetskis where id = v_id for update;
  if p ? 'nome' then v.nome := left(coalesce(nullif(trim(p->>'nome'),''), v.nome), 60); end if;
  if p ? 'modelo' then v.modelo := nullif(left(trim(coalesce(p->>'modelo','')),60),''); end if;
  if p ? 'pessoas' then v.pessoas := greatest(1, least(3, coalesce((p->>'pessoas')::int, 2))); end if;
  if p ? 'chave_aprendiz' then v.chave_aprendiz := coalesce((p->>'chave_aprendiz')::boolean, true); end if;
  if p ? 'min_minutos' then v.min_minutos := (p->>'min_minutos')::int; end if;
  if p ? 'neto_hora' then v.neto_hora := nullif(p->>'neto_hora','')::numeric; end if;
  if p ? 'precos' then
    if jsonb_typeof(p->'precos') <> 'object' then raise exception 'PRECOS'; end if;
    for k, val in select * from jsonb_each_text(p->'precos') loop
      if k ~ '^(baixa|media|alta|reveillon):\d{2,3}$' then
        mm := split_part(k, ':', 2)::int;
        if mm < 30 or mm > 180 or mm % 30 <> 0 then raise exception 'PRECOS'; end if;
      elsif k ~ '^\d{2,3}$' then
        if k::int < 15 or k::int > 180 or k::int % 15 <> 0 then raise exception 'PRECOS'; end if;
      else raise exception 'PRECOS';
      end if;
      if val is not null and val <> '' and (val !~ '^\d+(\.\d+)?$' or val::numeric < 0 or val::numeric > 30000) then raise exception 'PRECOS'; end if;
    end loop;
    select coalesce(jsonb_object_agg(key, to_jsonb(value::numeric)), '{}'::jsonb) into v.precos
      from jsonb_each_text(p->'precos') where value is not null and value <> '';
    -- tempo maior nunca sai mais caro por minuto que um tempo menor (Rodrigo 2026-11-17: 2 h no máximo o dobro de 1 h)
    select a.e || ':' || b.m into k
      from (select split_part(key, ':', 1) e, split_part(key, ':', 2)::int m, value::numeric x from jsonb_each_text(v.precos) where key like '%:%') a
      join (select split_part(key, ':', 1) e, split_part(key, ':', 2)::int m, value::numeric x from jsonb_each_text(v.precos) where key like '%:%') b
        on b.e = a.e and b.m > a.m and a.x > 0 and b.x > 0 and b.x * a.m > a.x * b.m
      order by b.m limit 1;
    if k is not null then raise exception 'PRECO_SOBE:%', k; end if;
  end if;
  if p ? 'fotos' then
    fotos := p->'fotos';
    if jsonb_typeof(fotos) <> 'array' or jsonb_array_length(fotos) > 15 then raise exception 'FOTOS'; end if;
    if exists (select 1 from jsonb_array_elements_text(fotos) f
               where f !~ ('^https://sqoperylsqcbcjpcrlnp\.supabase\.co/storage/v1/object/public/lanchas/jetski-' || v_id::text || '/[A-Za-z0-9._-]+$')
                 and f !~ ('^https://www\.lanchaembuzios\.com\.br/img/jetski/jetski-' || v_id::text || '/[A-Za-z0-9._-]+$')) then
      raise exception 'FOTOS'; end if;
    v.fotos := fotos;
  end if;
  if adm and p ? 'oculto' then v.oculto := coalesce((p->>'oculto')::boolean, true); end if;
  if adm and p ? 'ativo' then v.ativo := coalesce((p->>'ativo')::boolean, true); end if;
  update public.jetskis set nome = v.nome, modelo = v.modelo, pessoas = v.pessoas, chave_aprendiz = v.chave_aprendiz,
    min_minutos = v.min_minutos, neto_hora = v.neto_hora, precos = v.precos, fotos = v.fotos,
    oculto = v.oculto, ativo = v.ativo, atualizado_em = now()
  where id = v_id;
  return v_id;
end $function$;

revoke all on function public.jetski_salvar(jsonb) from public, anon;
grant execute on function public.jetski_salvar(jsonb) to authenticated, service_role;

update public.jetskis set fotos = to_jsonb(array['https://www.lanchaembuzios.com.br/img/jetski/jetski-618cc918-e462-494b-9b2d-42b9427328ae/2026-12-23_passeio1-gti-1.jpg','https://www.lanchaembuzios.com.br/img/jetski/jetski-618cc918-e462-494b-9b2d-42b9427328ae/2026-12-23_passeio1-gti-2.jpg','https://www.lanchaembuzios.com.br/img/jetski/jetski-618cc918-e462-494b-9b2d-42b9427328ae/2026-12-23_passeio1-gti-3.jpg']) where id = '618cc918-e462-494b-9b2d-42b9427328ae';
update public.jetskis set fotos = to_jsonb(array['https://www.lanchaembuzios.com.br/img/jetski/jetski-5c19c1cc-0f3f-43f8-b41e-e09127f37a63/2026-12-23_passeio2-gtx-1.jpg','https://www.lanchaembuzios.com.br/img/jetski/jetski-5c19c1cc-0f3f-43f8-b41e-e09127f37a63/2026-12-23_passeio2-gtx-2.jpg','https://www.lanchaembuzios.com.br/img/jetski/jetski-5c19c1cc-0f3f-43f8-b41e-e09127f37a63/2026-12-23_passeio2-gtx-3.jpg','https://www.lanchaembuzios.com.br/img/jetski/jetski-5c19c1cc-0f3f-43f8-b41e-e09127f37a63/2026-12-23_passeio2-gtx-4.jpg','https://www.lanchaembuzios.com.br/img/jetski/jetski-5c19c1cc-0f3f-43f8-b41e-e09127f37a63/2026-12-23_passeio2-gtx-5.jpg']) where id = '5c19c1cc-0f3f-43f8-b41e-e09127f37a63';
update public.jetskis set fotos = to_jsonb(array['https://www.lanchaembuzios.com.br/img/jetski/jetski-7377751e-3815-4f8e-af90-b4ccbbad2a3d/2026-12-23_passeio3-gti-1.jpg','https://www.lanchaembuzios.com.br/img/jetski/jetski-7377751e-3815-4f8e-af90-b4ccbbad2a3d/2026-12-23_passeio3-gti-2.jpg','https://www.lanchaembuzios.com.br/img/jetski/jetski-7377751e-3815-4f8e-af90-b4ccbbad2a3d/2026-12-23_passeio3-gti-3.jpg']) where id = '7377751e-3815-4f8e-af90-b4ccbbad2a3d';
update public.jetskis set fotos = to_jsonb(array['https://www.lanchaembuzios.com.br/img/jetski/jetski-d3db1120-aa89-4c80-bcac-0fb7d1ba320d/2026-12-23_passeio4-gti-1.jpg','https://www.lanchaembuzios.com.br/img/jetski/jetski-d3db1120-aa89-4c80-bcac-0fb7d1ba320d/2026-12-23_passeio4-gti-2.jpg','https://www.lanchaembuzios.com.br/img/jetski/jetski-d3db1120-aa89-4c80-bcac-0fb7d1ba320d/2026-12-23_passeio4-gti-3.jpg']) where id = 'd3db1120-aa89-4c80-bcac-0fb7d1ba320d';
