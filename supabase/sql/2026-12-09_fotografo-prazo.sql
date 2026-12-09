-- publicar: auto
-- Fotógrafo (Rodrigo 2026-12-09): prazos de entrega só 24 h, 48 h ou 72 h ("na hora é impossível, ele tem que editar").
-- O cliente recebe todas as fotos com marca d'água, escolhe as do pacote e elas recebem tratamento leve. Idempotente.
alter table public.fotografos drop constraint if exists fotografos_prazo_check;
update public.fotografos set prazo = case prazo when 'hora' then '24h' when '3d' then '72h' when '7d' then '72h' else prazo end
 where prazo in ('hora','3d','7d');
alter table public.fotografos add constraint fotografos_prazo_check check (prazo is null or prazo in ('24h','48h','72h'));

create or replace function public.fotografo_salvar(p jsonb)
returns uuid language plpgsql security definer set search_path to 'public' as $$
declare v_id uuid := nullif(p->>'id', '')::uuid; v public.fotografos; adm boolean := public.e_admin(); d numeric; pc int;
begin
  if auth.uid() is null then raise exception 'SEM_LOGIN'; end if;
  if v_id is null then select id into v_id from public.fotografos where user_id = auth.uid(); end if;
  if v_id is null or not public.pode_fotografo(v_id) then raise exception 'SEM_PERMISSAO'; end if;
  select * into v from public.fotografos where id = v_id for update;
  if p ? 'nome' then v.nome := left(coalesce(nullif(btrim(p->>'nome'), ''), v.nome), 60); end if;
  if p ? 'bio' then v.bio := nullif(left(btrim(coalesce(p->>'bio', '')), 500), ''); end if;
  if p ? 'obs' then v.obs := nullif(left(btrim(coalesce(p->>'obs', '')), 300), ''); end if;
  if p ? 'whatsapp' then v.whatsapp := nullif(left(btrim(coalesce(p->>'whatsapp', '')), 30), ''); end if;
  if p ? 'instagram' then
    v.instagram := nullif(regexp_replace(btrim(coalesce(p->>'instagram', '')), '^@|^https?://(www\.)?instagram\.com/|/$', '', 'g'), '');
    if v.instagram is not null and v.instagram !~ '^[A-Za-z0-9._]{1,30}$' then raise exception 'INSTAGRAM'; end if;
  end if;
  if p ? 'diaria' then
    d := nullif(p->>'diaria', '')::numeric;
    if d is not null and (d < 200 or d > 800) then raise exception 'DIARIA'; end if;
    v.diaria := round(d);
  end if;
  if p ? 'qtd_fotos' then
    v.qtd_fotos := nullif(p->>'qtd_fotos', '')::int;
    if v.qtd_fotos is not null and (v.qtd_fotos < 0 or v.qtd_fotos > 1000) then raise exception 'PACOTE'; end if;
  end if;
  if p ? 'qtd_videos' then
    v.qtd_videos := nullif(p->>'qtd_videos', '')::int;
    if v.qtd_videos is not null and (v.qtd_videos < 0 or v.qtd_videos > 50) then raise exception 'PACOTE'; end if;
  end if;
  if p ? 'drone' then v.drone := coalesce((p->>'drone')::boolean, false); end if;
  if p ? 'prazo' then
    v.prazo := nullif(p->>'prazo', '');
    if v.prazo is not null and v.prazo not in ('24h','48h','72h') then raise exception 'PRAZO'; end if;
  end if;
  if p ? 'foto' then
    v.foto := nullif(p->>'foto', '');
    -- foto do perfil: enviada pelo app ou a do Google (quem entrou com o Google já tem foto)
    if v.foto is not null and v.foto !~ ('^https://sqoperylsqcbcjpcrlnp\.supabase\.co/storage/v1/object/public/lanchas/fotografo-' || v_id::text || '/[A-Za-z0-9._-]+$')
       and v.foto !~ '^https://lh3\.googleusercontent\.com/[A-Za-z0-9._~=/-]{1,350}$' then raise exception 'FOTOS'; end if;
  end if;
  if p ? 'fotos' then
    if jsonb_typeof(p->'fotos') <> 'array' or jsonb_array_length(p->'fotos') > 8 then raise exception 'FOTOS'; end if;
    if exists (select 1 from jsonb_array_elements_text(p->'fotos') x
               where x !~ ('^https://sqoperylsqcbcjpcrlnp\.supabase\.co/storage/v1/object/public/lanchas/fotografo-' || v_id::text || '/[A-Za-z0-9._-]+$')) then raise exception 'FOTOS'; end if;
    v.fotos := p->'fotos';
  end if;
  if p ? 'videos' then
    if jsonb_typeof(p->'videos') <> 'array' or jsonb_array_length(p->'videos') > 3 then raise exception 'VIDEOS'; end if;
    if exists (select 1 from jsonb_array_elements_text(p->'videos') x
               where x !~ ('^https://sqoperylsqcbcjpcrlnp\.supabase\.co/storage/v1/object/public/fotografo-videos/fotografo-' || v_id::text || '/[A-Za-z0-9._-]+$')) then raise exception 'VIDEOS'; end if;
    v.videos := p->'videos';
  end if;
  if adm and p ? 'comissao_pct' then
    pc := (p->>'comissao_pct')::int;
    if pc is null or pc < 5 or pc > 20 then raise exception 'COMISSAO'; end if;
    v.comissao_pct := pc;
  end if;
  if adm and p ? 'oculto' then v.oculto := coalesce((p->>'oculto')::boolean, true); end if;
  if adm and p ? 'ativo' then v.ativo := coalesce((p->>'ativo')::boolean, true); end if;
  -- foto de perfil obrigatória para aparecer no site (Rodrigo 2026-12-09)
  if not v.oculto and v.foto is null then raise exception 'SEM_FOTO'; end if;
  -- e pelo menos 2 exemplos do trabalho (fotos ou vídeos), para o cliente ver o que está contratando
  if not v.oculto and jsonb_array_length(v.fotos) + jsonb_array_length(v.videos) < 2 then raise exception 'SEM_EXEMPLOS'; end if;
  -- e o pacote: quantas fotos ou vídeos e o prazo de entrega
  if not v.oculto and (coalesce(v.qtd_fotos, 0) + coalesce(v.qtd_videos, 0) < 1 or v.prazo is null) then raise exception 'SEM_PACOTE'; end if;
  update public.fotografos set nome = v.nome, bio = v.bio, obs = v.obs, whatsapp = v.whatsapp, instagram = v.instagram, diaria = v.diaria,
    qtd_fotos = v.qtd_fotos, qtd_videos = v.qtd_videos, drone = v.drone, prazo = v.prazo, foto = v.foto, fotos = v.fotos, videos = v.videos, comissao_pct = v.comissao_pct, oculto = v.oculto, ativo = v.ativo, atualizado_em = now()
   where id = v_id;
  return v_id;
end $$;
