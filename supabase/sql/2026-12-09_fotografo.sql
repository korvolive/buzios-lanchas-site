-- publicar: auto
-- Fotógrafo como serviço adicional do passeio (Rodrigo 2026-12-09, conversa "Vender serviço de fotógrafo no site").
-- * Perfil "fotógrafo" (igual ao vendedor: o administrador cadastra pelo e-mail). Ele mesmo põe foto, apresentação,
--   o que está incluso (foto, vídeo, drone, edição, entrega...) e a diária (R$ 100 a R$ 600).
-- * Comissão da Búzios por fotógrafo, só o administrador muda (padrão 15%, de 5% a 20%). O cliente vê só o preço final
--   (diária + comissão, arredondada de R$ 10 em R$ 10 como no jetski).
-- * Um passeio por dia por fotógrafo (dia inteiro, qualquer horário). Calendário dele bloqueia os dias fechados por fora.
-- * O fotógrafo ocupa um lugar na embarcação: com fotógrafo, até capacidade - 1 pessoas.
-- * Pago online, inteiro, junto com o sinal da lancha (igual ao jetski). O líquido (diária) vai para o fotógrafo pelo Asaas
--   depois que o passeio termina, como a comissão do vendedor, e só com o dinheiro do pedido já caído.
-- * Fica escondido (oculto) até o administrador mostrar no site: nada muda para o cliente antes disso.
-- Idempotente.

create table if not exists public.fotografos (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null unique references auth.users(id) on delete cascade,
  nome text not null check (char_length(nome) between 1 and 60),
  foto text check (foto is null or char_length(foto) <= 400),
  fotos jsonb not null default '[]'::jsonb check (jsonb_typeof(fotos) = 'array' and jsonb_array_length(fotos) <= 8),
  bio text check (bio is null or char_length(bio) <= 500),
  inclui jsonb not null default '[]'::jsonb check (jsonb_typeof(inclui) = 'array' and jsonb_array_length(inclui) <= 20),
  obs text check (obs is null or char_length(obs) <= 300),
  instagram text check (instagram is null or instagram ~ '^[A-Za-z0-9._]{1,30}$'),
  whatsapp text check (whatsapp is null or char_length(whatsapp) <= 30),
  diaria numeric check (diaria is null or (diaria >= 100 and diaria <= 600)),
  comissao_pct int not null default 15 check (comissao_pct between 5 and 20),
  ativo boolean not null default true,
  oculto boolean not null default true,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);
alter table public.fotografos enable row level security;
-- exemplos em vídeo (Rodrigo 2026-12-09): até 3 vídeos enviados para o nosso site (sem link externo); fotos de exemplo ficam em "fotos"
alter table public.fotografos add column if not exists videos jsonb not null default '[]'::jsonb check (jsonb_typeof(videos) = 'array' and jsonb_array_length(videos) <= 3);

create table if not exists public.fotografo_dias (
  id bigint generated always as identity primary key,
  fotografo uuid not null references public.fotografos(id) on delete cascade,
  data date not null,
  tipo text not null default 'bloqueio' check (tipo in ('bloqueio', 'passeio')),
  pedido_id bigint references public.pedidos(id) on delete set null,
  obs text check (obs is null or char_length(obs) <= 120),
  criado_por uuid default auth.uid(),
  criado_em timestamptz not null default now(),
  removido_em timestamptz
);
alter table public.fotografo_dias enable row level security;
-- um passeio (ou bloqueio) por dia por fotógrafo
create unique index if not exists fotografo_dias_um_por_dia on public.fotografo_dias (fotografo, data) where removido_em is null;
create index if not exists fotografo_dias_pedido on public.fotografo_dias (pedido_id) where removido_em is null;

alter table public.pedidos add column if not exists fotografo uuid references public.fotografos(id);
alter table public.pedidos add column if not exists fotografo_valor numeric;      -- o que o cliente paga (diária + comissão)
alter table public.pedidos add column if not exists fotografo_neto numeric;       -- diária do fotógrafo (o que ele recebe)
alter table public.pedidos add column if not exists fotografo_pct int;            -- comissão da Búzios no momento do pedido
alter table public.pedidos add column if not exists fotografo_repasse text;       -- 'asaas:<id>' (ou 'asaas:enviando')
alter table public.pedidos add column if not exists fotografo_repasse_em timestamptz;

-- avisos já mandados (fotógrafo "f" e cliente "c"): confirmado (com assinatura de data/horário/embarque), véspera e início
create table if not exists public.foto_avisos (
  pedido_id bigint not null references public.pedidos(id) on delete cascade,
  quem text not null check (quem in ('f', 'c')),
  tipo text not null check (tipo in ('conf', 'vespera', 'inicio')),
  assinatura text,
  em timestamptz not null default now(),
  primary key (pedido_id, quem, tipo)
);
alter table public.foto_avisos enable row level security; -- só o servidor (sem políticas)

-- o que está incluso: lista fechada (o site traduz cada item)
create or replace function public.fotografo_itens()
returns text[] language sql immutable set search_path to 'public' as $$
  select array['fotos','edicao','todas','video','reels','drone','sub','entrega24','entrega3','entrega7','link']
$$;

-- valor do cliente: diária + comissão da Búzios (arredondada de R$ 10 em R$ 10)
create or replace function public.fotografo_valor(diaria numeric, pct int)
returns numeric language sql immutable set search_path to 'public' as $$
  select case when diaria is null or diaria <= 0 then null
    else diaria + round(diaria * greatest(least(coalesce(pct, 15), 20), 5) / 100.0 / 10) * 10 end
$$;

-- lugares da embarcação (dados.capacidade, ex. "16" ou "até 16 pessoas"); null = sem limite conhecido
create or replace function public.lancha_capacidade(p_lancha text)
returns int language sql stable security definer set search_path to 'public' as $$
  select nullif(substring(coalesce(l.dados->>'capacidade', '') from '\d+'), '')::int from public.lanchas l where l.slug = p_lancha
$$;

create or replace function public.pode_fotografo(f uuid)
returns boolean language sql stable security definer set search_path to 'public' as $$
  select public.e_admin() or exists (select 1 from public.fotografos x where x.id = f and x.user_id = auth.uid())
$$;
revoke all on function public.pode_fotografo(uuid) from public, anon;
grant execute on function public.pode_fotografo(uuid) to authenticated;

do $p$ begin if not exists (select 1 from pg_policies where schemaname='public' and tablename='fotografos' and policyname='fotografos: ele e admin leem') then
  create policy "fotografos: ele e admin leem" on public.fotografos for select using (user_id = auth.uid() or public.e_admin());
end if; end $p$;
do $p$ begin if not exists (select 1 from pg_policies where schemaname='public' and tablename='fotografo_dias' and policyname='fotografo_dias: ele e admin leem') then
  create policy "fotografo_dias: ele e admin leem" on public.fotografo_dias for select using (public.pode_fotografo(fotografo));
end if; end $p$;
-- escrita só pelas funções abaixo
revoke insert, update, delete on public.fotografos, public.fotografo_dias from anon, authenticated;
grant select on public.fotografos, public.fotografo_dias to authenticated;

-- fotos no bucket das lanchas: pasta fotografo-<id> (mesma política do jetski; só ele ou o administrador envia)
create or replace function public.pode_editar_jetski_pasta(pasta text)
returns boolean language sql stable security definer set search_path to 'public' as $$
  select case
    when pasta ~ '^jetski-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then public.pode_jetski(substr(pasta, 8)::uuid)
    when pasta ~ '^fotografo-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then public.pode_fotografo(substr(pasta, 11)::uuid)
    else false end
$$;

-- vídeos de exemplo do fotógrafo: arquivo no nosso armazenamento (até 50 MB, mp4/mov/webm), público para tocar no site
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('fotografo-videos', 'fotografo-videos', true, 52428800, array['video/mp4', 'video/quicktime', 'video/webm'])
on conflict (id) do update set public = true, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;
do $p$ begin
  if not exists (select 1 from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname = 'fotografo-videos: todos leem') then
    create policy "fotografo-videos: todos leem" on storage.objects for select using (bucket_id = 'fotografo-videos');
  end if;
  if not exists (select 1 from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname = 'fotografo-videos: ele envia') then
    create policy "fotografo-videos: ele envia" on storage.objects for insert to authenticated
      with check (bucket_id = 'fotografo-videos' and (storage.foldername(name))[1] like 'fotografo-%' and public.pode_editar_jetski_pasta((storage.foldername(name))[1]));
  end if;
  if not exists (select 1 from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname = 'fotografo-videos: ele apaga') then
    create policy "fotografo-videos: ele apaga" on storage.objects for delete to authenticated
      using (bucket_id = 'fotografo-videos' and (storage.foldername(name))[1] like 'fotografo-%' and public.pode_editar_jetski_pasta((storage.foldername(name))[1]));
  end if;
end $p$;

-- ===== pedido com fotógrafo =====
-- confere e põe o valor (o que veio da tela é só pedido); o cliente não troca depois de pedir (só o servidor ou o administrador)
create or replace function public.tg_pedido_fotografo()
returns trigger language plpgsql security definer set search_path to 'public' as $$
declare f public.fotografos; cap int; tela boolean := auth.uid() is not null and not public.e_admin();
begin
  if tg_op = 'UPDATE' then
    if tela and (new.fotografo, new.fotografo_valor, new.fotografo_neto, new.fotografo_pct)
        is distinct from (old.fotografo, old.fotografo_valor, old.fotografo_neto, old.fotografo_pct) then
      new.fotografo := old.fotografo; new.fotografo_valor := old.fotografo_valor; new.fotografo_neto := old.fotografo_neto; new.fotografo_pct := old.fotografo_pct;
    end if;
    if tela and (new.fotografo_repasse, new.fotografo_repasse_em) is distinct from (old.fotografo_repasse, old.fotografo_repasse_em) then
      new.fotografo_repasse := old.fotografo_repasse; new.fotografo_repasse_em := old.fotografo_repasse_em;
    end if;
    if new.fotografo is not distinct from old.fotografo then return new; end if; -- valor combinado fica
    if old.fotografo_repasse is not null then raise exception 'FOTOGRAFO_PAGO'; end if;
  else
    new.fotografo_repasse := null; new.fotografo_repasse_em := null;
  end if;
  if new.fotografo is null then
    new.fotografo_valor := null; new.fotografo_neto := null; new.fotografo_pct := null; return new;
  end if;
  select * into f from public.fotografos where id = new.fotografo;
  if f.id is null or not f.ativo or f.diaria is null or (f.oculto and not public.e_admin() and auth.uid() is not null) then raise exception 'FOTOGRAFO_INDISPONIVEL'; end if;
  if f.user_id = new.cliente then raise exception 'FOTOGRAFO_INDISPONIVEL'; end if;
  -- o fotógrafo ocupa um lugar: com fotógrafo, até capacidade - 1 pessoas
  cap := public.lancha_capacidade(new.lancha);
  if cap is not null and coalesce(new.pessoas, 0) + 1 > cap then raise exception 'FOTOGRAFO_LOTACAO'; end if;
  if exists (select 1 from public.fotografo_dias d where d.fotografo = new.fotografo and d.data = new.data and d.removido_em is null
               and d.pedido_id is distinct from new.id) then raise exception 'FOTOGRAFO_OCUPADO'; end if;
  new.fotografo_neto := f.diaria; new.fotografo_pct := f.comissao_pct; new.fotografo_valor := public.fotografo_valor(f.diaria, f.comissao_pct);
  return new;
end $$;
drop trigger if exists pedido_fotografo on public.pedidos;
create trigger pedido_fotografo before insert or update on public.pedidos
  for each row execute function public.tg_pedido_fotografo();

-- avisa o cliente no chat se o fotógrafo foi pego por outro cliente enquanto o prazo de pagamento estava vencido
create or replace function public.fotografo_avisa_conflito(pid bigint)
returns void language plpgsql security definer set search_path to 'public' as $$
declare p public.pedidos; cid bigint; tx text;
begin
  select * into p from public.pedidos where id = pid;
  if p.id is null or p.cliente is null then return; end if;
  if exists (select 1 from public.mensagens m where m.pedido = pid and m.sistema = 'fotografo-conflito') then return; end if;
  select id into cid from public.conversas where tipo = 'suporte' and cliente = p.cliente;
  if cid is null then return; end if;
  tx := format('O fotógrafo que você escolheu para %s foi contratado por outro cliente enquanto o prazo de pagamento estava vencido. A Búzios Lanchas vai falar com você aqui para combinar outro fotógrafo ou devolver o valor dele.', to_char(p.data, 'DD/MM'));
  insert into public.mensagens(conversa, autor, texto, sistema, pedido) values (cid, null, tx, 'fotografo-conflito', p.id);
  update public.conversas set ultima_em = now(), ultima_msg = left(tx, 80), encerrada_em = null where id = cid;
exception when others then null;
end $$;
revoke all on function public.fotografo_avisa_conflito(bigint) from public, anon, authenticated;

-- o dia do fotógrafo fica preso enquanto o pedido está vivo (pendente no prazo ou pago) e solta quando ele cai
create or replace function public.tg_pedido_fotografo_dia()
returns trigger language plpgsql security definer set search_path to 'public' as $$
declare vivo boolean := new.fotografo is not null and coalesce(new.motivo, '') <> 'credito'
    and (new.status = 'aprovado' or (new.status = 'pendente' and (new.prazo_vencido_em is null or new.comprovante_em is not null)));
  u bigint;
begin
  select id into u from public.fotografo_dias where pedido_id = new.id and removido_em is null limit 1;
  if not vivo then
    if u is not null then update public.fotografo_dias set removido_em = now() where id = u; end if;
    return null;
  end if;
  if u is null then
    begin
      insert into public.fotografo_dias (fotografo, data, tipo, pedido_id, criado_por) values (new.fotografo, new.data, 'passeio', new.id, new.cliente);
    exception when unique_violation then
      -- pagamento confirmando: nunca derruba (avisa o cliente no chat; o administrador resolve)
      if tg_op = 'UPDATE' and new.status = 'aprovado' then
        raise warning 'FOTOGRAFO_CONFLITO pedido % pago mas o fotógrafo ficou ocupado', new.id;
        perform public.fotografo_avisa_conflito(new.id);
      else
        raise exception 'FOTOGRAFO_OCUPADO';
      end if;
    end;
  else
    begin
      update public.fotografo_dias set fotografo = new.fotografo, data = new.data
       where id = u and (fotografo, data) is distinct from (new.fotografo, new.data);
    exception when unique_violation then raise exception 'FOTOGRAFO_OCUPADO';
    end;
  end if;
  return null;
end $$;
drop trigger if exists pedido_fotografo_dia on public.pedidos;
create trigger pedido_fotografo_dia after insert or update on public.pedidos
  for each row execute function public.tg_pedido_fotografo_dia();
revoke all on function public.tg_pedido_fotografo() from public, anon, authenticated;
revoke all on function public.tg_pedido_fotografo_dia() from public, anon, authenticated;

-- ===== site: fotógrafos à venda (sem WhatsApp nem conta) =====
create or replace function public.fotografos_site(p_data date default null)
returns jsonb language sql stable security definer set search_path to 'public' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', f.id, 'nome', f.nome, 'foto', f.foto, 'fotos', f.fotos, 'videos', f.videos, 'bio', f.bio, 'inclui', f.inclui, 'obs', f.obs,
      'instagram', f.instagram, 'valor', public.fotografo_valor(f.diaria, f.comissao_pct),
      'livre', p_data is null or not exists (select 1 from public.fotografo_dias d where d.fotografo = f.id and d.data = p_data and d.removido_em is null))
    order by public.fotografo_valor(f.diaria, f.comissao_pct), f.nome), '[]'::jsonb)
  from public.fotografos f
  where f.ativo and not f.oculto and f.diaria is not null and f.foto is not null
    and jsonb_array_length(f.fotos) + jsonb_array_length(f.videos) >= 2
$$;
revoke all on function public.fotografos_site(date) from public;
grant execute on function public.fotografos_site(date) to anon, authenticated;

-- ===== administrador =====
create or replace function public.fotografo_cadastrar(p_email text, p_nome text default null)
returns uuid language plpgsql security definer set search_path to 'public', 'auth' as $$
declare u record; v uuid;
begin
  if not public.e_admin() then raise exception 'SO_ADMIN'; end if;
  select * into u from public.usuario_por_email(p_email);
  if u.user_id is null then raise exception 'SEM_CONTA'; end if;
  select id into v from public.fotografos where user_id = u.user_id;
  if v is not null then update public.fotografos set ativo = true, atualizado_em = now() where id = v; return v; end if;
  insert into public.fotografos (user_id, nome) values (u.user_id, left(coalesce(nullif(btrim(p_nome), ''), nullif(btrim(u.nome), ''), 'Fotógrafo'), 60)) returning id into v;
  return v;
end $$;
revoke all on function public.fotografo_cadastrar(text, text) from public, anon;
grant execute on function public.fotografo_cadastrar(text, text) to authenticated;

create or replace function public.fotografos_admin()
returns table (id uuid, user_id uuid, nome text, foto text, diaria numeric, comissao_pct int, valor numeric, ativo boolean, oculto boolean,
               conta_ok boolean, proximos int, email text)
language sql stable security definer set search_path to 'public', 'auth' as $$
  select f.id, f.user_id, f.nome, f.foto, f.diaria, f.comissao_pct, public.fotografo_valor(f.diaria, f.comissao_pct), f.ativo, f.oculto,
         exists (select 1 from public.asaas_contas c where c.user_id = f.user_id and c.aprovada_em is not null),
         (select count(*)::int from public.fotografo_dias d where d.fotografo = f.id and d.tipo = 'passeio' and d.removido_em is null
            and d.data >= (now() at time zone 'America/Sao_Paulo')::date),
         (select x.email::text from auth.users x where x.id = f.user_id)
  from public.fotografos f where public.e_admin() order by f.ativo desc, f.nome
$$;
revoke all on function public.fotografos_admin() from public, anon;
grant execute on function public.fotografos_admin() to authenticated;

-- ===== o próprio fotógrafo (ou o administrador) =====
create or replace function public.fotografo_salvar(p jsonb)
returns uuid language plpgsql security definer set search_path to 'public' as $$
declare v_id uuid := nullif(p->>'id', '')::uuid; v public.fotografos; adm boolean := public.e_admin(); it text; d numeric; pc int;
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
    if d is not null and (d < 100 or d > 600) then raise exception 'DIARIA'; end if;
    v.diaria := round(d);
  end if;
  if p ? 'inclui' then
    if jsonb_typeof(p->'inclui') <> 'array' then raise exception 'INCLUI'; end if;
    for it in select jsonb_array_elements_text(p->'inclui') loop
      if not it = any(public.fotografo_itens()) then raise exception 'INCLUI'; end if;
    end loop;
    select coalesce(jsonb_agg(x order by x), '[]'::jsonb) into v.inclui from (select distinct jsonb_array_elements_text(p->'inclui') x) s;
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
  update public.fotografos set nome = v.nome, bio = v.bio, obs = v.obs, whatsapp = v.whatsapp, instagram = v.instagram, diaria = v.diaria,
    inclui = v.inclui, foto = v.foto, fotos = v.fotos, videos = v.videos, comissao_pct = v.comissao_pct, oculto = v.oculto, ativo = v.ativo, atualizado_em = now()
   where id = v_id;
  return v_id;
end $$;
revoke all on function public.fotografo_salvar(jsonb) from public, anon;
grant execute on function public.fotografo_salvar(jsonb) to authenticated;

-- calendário: bloquear/desbloquear um dia (dia com passeio não sai por aqui)
create or replace function public.fotografo_bloquear(p_data date, p_bloquear boolean, p_obs text default null, p_fotografo uuid default null)
returns boolean language plpgsql security definer set search_path to 'public' as $$
declare f uuid := p_fotografo; hoje date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  if auth.uid() is null then raise exception 'SEM_LOGIN'; end if;
  if f is null then select id into f from public.fotografos where user_id = auth.uid(); end if;
  if f is null or not public.pode_fotografo(f) then raise exception 'SEM_PERMISSAO'; end if;
  if p_data is null or p_data < hoje or p_data > hoje + interval '2 years' then raise exception 'DATA'; end if;
  if p_bloquear then
    if exists (select 1 from public.fotografo_dias where fotografo = f and data = p_data and removido_em is null) then return true; end if;
    insert into public.fotografo_dias (fotografo, data, tipo, obs) values (f, p_data, 'bloqueio', nullif(left(btrim(coalesce(p_obs, '')), 120), ''));
  else
    if exists (select 1 from public.fotografo_dias where fotografo = f and data = p_data and removido_em is null and tipo = 'passeio') then raise exception 'TEM_PASSEIO'; end if;
    update public.fotografo_dias set removido_em = now() where fotografo = f and data = p_data and removido_em is null and tipo = 'bloqueio';
  end if;
  return true;
end $$;
revoke all on function public.fotografo_bloquear(date, boolean, text, uuid) from public, anon;
grant execute on function public.fotografo_bloquear(date, boolean, text, uuid) to authenticated;

-- agenda do fotógrafo: bloqueios e passeios. Nome e WhatsApp do cliente só depois do sinal pago (pedido aprovado)
create or replace function public.fotografo_agenda(p_fotografo uuid default null)
returns table (data date, tipo text, obs text, pedido bigint, lancha text, horario text, hora_ini text, hora_fim text, embarque text,
               pessoas int, pago boolean, cliente text, whatsapp text, valor numeric, repasse text)
language plpgsql stable security definer set search_path to 'public' as $$
declare f uuid := p_fotografo;
begin
  if f is null then select id into f from public.fotografos where user_id = auth.uid(); end if;
  if f is null or not public.pode_fotografo(f) then return; end if;
  return query
  select d.data, d.tipo, d.obs, p.id, l.nome, p.horario,
         coalesce(an.hora_ini, p.hora_ini), coalesce(an.hora_fim, p.hora_fim), coalesce(an.embarque, p.embarque),
         coalesce(an.pessoas, p.pessoas), p.status = 'aprovado',
         case when p.status = 'aprovado' then coalesce(nullif(btrim(an.cliente), ''), c.nome) end,
         case when p.status = 'aprovado' then coalesce(nullif(btrim(an.telefone), ''), c.whatsapp) end,
         p.fotografo_neto, p.fotografo_repasse
    from public.fotografo_dias d
    left join public.pedidos p on p.id = d.pedido_id
    left join public.lanchas l on l.slug = p.lancha
    left join public.anotacoes an on an.bloqueio_id = p.bloqueio_id
    left join public.clientes c on c.user_id = p.cliente
   where d.fotografo = f and d.removido_em is null and d.data >= (now() at time zone 'America/Sao_Paulo')::date - 60
   order by d.data;
end $$;
revoke all on function public.fotografo_agenda(uuid) from public, anon;
grant execute on function public.fotografo_agenda(uuid) to authenticated;

-- fotógrafo dos pedidos na tela (cliente: os dele; administrador e equipe do painel: todos). WhatsApp só com o passeio confirmado
create or replace function public.meus_fotografos(p_ids bigint[])
returns table (pedido bigint, fotografo uuid, nome text, foto text, valor numeric, whatsapp text, instagram text, repasse text)
language sql stable security definer set search_path to 'public' as $$
  select p.id, f.id, f.nome, f.foto, p.fotografo_valor,
         case when p.status = 'aprovado' and p.bloqueio_id is not null then f.whatsapp end, f.instagram,
         case when public.e_admin() then p.fotografo_repasse end
    from public.pedidos p join public.fotografos f on f.id = p.fotografo
   where p.id = any(p_ids[1:300]) and auth.uid() is not null
     and (p.cliente = auth.uid() or public.e_admin() or exists (select 1 from public.papeis_painel pp where pp.user_id = auth.uid()))
$$;
revoke all on function public.meus_fotografos(bigint[]) from public, anon;
grant execute on function public.meus_fotografos(bigint[]) to authenticated;

-- ===== página de pagamento: pôr ou tirar o fotógrafo antes de pagar (só o servidor, depois de conferir o link) =====
create or replace function public.fotografo_pedido(pid bigint, p_fotografo uuid)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare p public.pedidos; f public.fotografos;
begin
  if coalesce(auth.role(), '') <> 'service_role' and current_user not in ('postgres', 'service_role') then raise exception 'Sem acesso'; end if;
  select * into p from public.pedidos where id = pid for update;
  if p.id is null then return jsonb_build_object('erro', 'pedido'); end if;
  if p.status <> 'pendente' then return jsonb_build_object('erro', 'status'); end if;
  if p.comprovante_em is not null
     or exists (select 1 from public.pagamentos_pp x where x.pedido = pid and (x.pago_em is not null or x.captura is not null or x.order_id is not null))
     or exists (select 1 from public.pagamentos_asaas a where a.pedido = pid and a.pago_em is not null) then return jsonb_build_object('erro', 'pago'); end if;
  if exists (select 1 from public.anotacoes a where a.bloqueio_id = p.bloqueio_id and a.grupo is not null) then return jsonb_build_object('erro', 'grupo'); end if;
  if p_fotografo is not null then
    select * into f from public.fotografos where id = p_fotografo;
    if f.id is null or not f.ativo or f.oculto or f.diaria is null then return jsonb_build_object('erro', 'indisponivel'); end if;
  end if;
  if p.fotografo is not distinct from p_fotografo then return jsonb_build_object('ok', true, 'valor', p.fotografo_valor); end if;
  begin
    update public.pedidos set fotografo = p_fotografo, atualizado_em = now() where id = pid returning * into p;
  exception when raise_exception then
    return jsonb_build_object('erro', case when sqlerrm like 'FOTOGRAFO_LOTACAO%' then 'lotacao' when sqlerrm like 'FOTOGRAFO_OCUPADO%' then 'ocupado' else 'indisponivel' end);
  end;
  return jsonb_build_object('ok', true, 'valor', p.fotografo_valor);
end $$;
revoke all on function public.fotografo_pedido(bigint, uuid) from public, anon, authenticated;
grant execute on function public.fotografo_pedido(bigint, uuid) to service_role;

-- ===== valor pago online: sinal da lancha + jetski + fotógrafo =====
create or replace function public.valor_online(p public.pedidos)
returns numeric language sql stable set search_path to 'public' as $$
  select case when coalesce(p.sinal_valor,0) > 0 then p.sinal_valor + coalesce(p.jetski_valor,0) + coalesce(p.fotografo_valor,0) else 0 end
$$;

drop function if exists public.pedido_grupo(bigint);
create function public.pedido_grupo(pid bigint)
returns table(id bigint, principal boolean, lancha text, status text, sinal_valor numeric, jetski_valor numeric, repasse_dono numeric, bloqueio_id bigint,
              pagar_ate timestamptz, horario text, hora_ini text, hora_fim text, jetski_min integer, jetski_cortesia integer, jetski_ini text,
              preco_base numeric, preco_cliente numeric, pessoas integer, fotografo_valor numeric)
language sql stable security definer set search_path to 'public' as $function$
  with me as (select a.grupo from public.pedidos p join public.anotacoes a on a.bloqueio_id = p.bloqueio_id where p.id = pid),
  pr as (select min(a.bloqueio_id) b from public.anotacoes a, me where me.grupo is not null and a.grupo = me.grupo),
  m as (select p.*, (p.bloqueio_id = pr.b) eh from public.pedidos p join public.anotacoes a on a.bloqueio_id = p.bloqueio_id, me, pr
         where me.grupo is not null and a.grupo = me.grupo and p.status in ('pendente', 'aprovado'))
  select m.id, m.eh, m.lancha, m.status, m.sinal_valor, m.jetski_valor, m.repasse_dono, m.bloqueio_id, m.pagar_ate, m.horario, m.hora_ini, m.hora_fim,
         m.jetski_min::int, m.jetski_cortesia::int, m.jetski_ini::text, m.preco_base, m.preco_cliente, m.pessoas, m.fotografo_valor
    from m order by m.eh desc, m.bloqueio_id
$function$;
revoke all on function public.pedido_grupo(bigint) from public, anon, authenticated;
grant execute on function public.pedido_grupo(bigint) to service_role;

-- funções que somam o jetski no valor online passam a somar também o fotógrafo (troca de texto conferida: se não achar, para)
create or replace function public._fotografo_troca(fn text, de text, para text)
returns void language plpgsql set search_path to 'public' as $$
declare d text;
begin
  d := pg_get_functiondef(fn::regprocedure);
  if position(para in d) > 0 then return; end if; -- já trocado
  if position(de in d) = 0 then raise exception 'fotografo: trecho não achado em %: %', fn, left(de, 80); end if;
  execute replace(d, de, para);
end $$;

do $$ begin
  -- sinal liberado: o valor do botão/chat é o que o cliente paga online
  perform public._fotografo_troca('public.liberar_sinal(bigint,numeric)', 'vt := v + coalesce(p.jetski_valor, 0);', 'vt := v + coalesce(p.jetski_valor, 0) + coalesce(p.fotografo_valor, 0);');
  perform public._fotografo_troca('public.liberar_sinal(bigint,numeric)',
    $q$case when coalesce(p.jetski_valor, 0) > 0 then 'o sinal da lancha com o jetski' else 'o sinal' end$q$,
    $q$case when coalesce(p.jetski_valor, 0) > 0 and coalesce(p.fotografo_valor, 0) > 0 then 'o sinal da lancha com o jetski e o fotógrafo' when coalesce(p.jetski_valor, 0) > 0 then 'o sinal da lancha com o jetski' when coalesce(p.fotografo_valor, 0) > 0 then 'o sinal da lancha com o fotógrafo' else 'o sinal' end$q$);
  perform public._fotografo_troca('public.dono_aprovar(uuid)', 'vt := v + coalesce(p.jetski_valor, 0);', 'vt := v + coalesce(p.jetski_valor, 0) + coalesce(p.fotografo_valor, 0);');
  perform public._fotografo_troca('public.dono_aprovar(uuid)',
    $q$case when coalesce(p.jetski_valor, 0) > 0 then 'o sinal da lancha com o jetski' else 'o sinal' end$q$,
    $q$case when coalesce(p.jetski_valor, 0) > 0 and coalesce(p.fotografo_valor, 0) > 0 then 'o sinal da lancha com o jetski e o fotógrafo' when coalesce(p.jetski_valor, 0) > 0 then 'o sinal da lancha com o jetski' when coalesce(p.fotografo_valor, 0) > 0 then 'o sinal da lancha com o fotógrafo' else 'o sinal' end$q$);
  perform public._fotografo_troca('public.mb_libera_sinal_sozinho()', 'vt := v + coalesce(new.jetski_valor, 0);', 'vt := v + coalesce(new.jetski_valor, 0) + coalesce(new.fotografo_valor, 0);');
  perform public._fotografo_troca('public.mb_libera_sinal_sozinho()',
    $q$case when coalesce(new.jetski_valor, 0) > 0 then 'o sinal da lancha com o jetski' else 'o sinal' end$q$,
    $q$case when coalesce(new.jetski_valor, 0) > 0 and coalesce(new.fotografo_valor, 0) > 0 then 'o sinal da lancha com o jetski e o fotógrafo' when coalesce(new.jetski_valor, 0) > 0 then 'o sinal da lancha com o jetski' when coalesce(new.fotografo_valor, 0) > 0 then 'o sinal da lancha com o fotógrafo' else 'o sinal' end$q$);
  -- PayPal da central: valor em reais com o fotógrafo
  perform public._fotografo_troca('public._convite_pagar(uuid,uuid)', 'select id, status, sinal_valor, jetski_valor into pd', 'select id, status, sinal_valor, jetski_valor, fotografo_valor into pd');
  perform public._fotografo_troca('public._convite_pagar(uuid,uuid)', 'pd.sinal_valor + coalesce(pd.jetski_valor, 0), now()', 'pd.sinal_valor + coalesce(pd.jetski_valor, 0) + coalesce(pd.fotografo_valor, 0), now()');
  perform public._fotografo_troca('public.ativar_conta_cliente(bigint,text)', 'select id, status, sinal_valor, jetski_valor, cliente into pd', 'select id, status, sinal_valor, jetski_valor, fotografo_valor, cliente into pd');
  perform public._fotografo_troca('public.ativar_conta_cliente(bigint,text)', 'pd.sinal_valor + coalesce(pd.jetski_valor, 0), now()', 'pd.sinal_valor + coalesce(pd.jetski_valor, 0) + coalesce(pd.fotografo_valor, 0), now()');
  perform public._fotografo_troca('public.conversao_paypal()', 'coalesce(p.sinal_valor, 0) + coalesce(p.jetski_valor, 0) into v', 'coalesce(p.sinal_valor, 0) + coalesce(p.jetski_valor, 0) + coalesce(p.fotografo_valor, 0) into v');
  -- troca de horário/valor: a central em moeda de fora acompanha na proporção (o fotógrafo entra nos dois lados)
  perform public._fotografo_troca('public.alterar_pedido(bigint,text,text,text,numeric,numeric)', 'returning preco_base, jetski_valor into ok, jn;', 'returning preco_base, coalesce(jetski_valor, 0) + coalesce(fotografo_valor, 0) into ok, jn;');
  perform public._fotografo_troca('public.alterar_pedido(bigint,text,text,text,numeric,numeric)', '(p.sinal_valor + coalesce(p.jetski_valor, 0))', '(p.sinal_valor + coalesce(p.jetski_valor, 0) + coalesce(p.fotografo_valor, 0))');
  perform public._fotografo_troca('public.trocar_horario_pedido(bigint,text)', 'returning preco_base, jetski_valor into ok, jn;', 'returning preco_base, coalesce(jetski_valor, 0) + coalesce(fotografo_valor, 0) into ok, jn;');
  perform public._fotografo_troca('public.trocar_horario_pedido(bigint,text)', '(p.sinal_valor + coalesce(p.jetski_valor, 0))', '(p.sinal_valor + coalesce(p.jetski_valor, 0) + coalesce(p.fotografo_valor, 0))');
  -- crédito: o fotógrafo ainda não pago volta para o cliente junto com o sinal
  perform public._fotografo_troca('public.virar_credito(bigint,date,numeric)', 'val := coalesce(v, a.sinal + jv);',
    $q$val := coalesce(v, a.sinal + jv + coalesce((select sum(p.fotografo_valor) from public.pedidos p where p.bloqueio_id = bid and p.status in ('aprovado', 'pendente') and p.fotografo_valor > 0 and p.fotografo_repasse is null), 0));$q$);
  -- cliente muda a data sozinho na página de pagamento: com fotógrafo, quem muda é o atendimento
  perform public._fotografo_troca('public._cliente_muda_bloqueio(pedidos)', 'or coalesce(p.jetski_valor, 0) > 0 or p.jetski_min is not null', 'or coalesce(p.jetski_valor, 0) > 0 or p.jetski_min is not null or p.fotografo is not null');
  -- vaga na hora de pagar: prazo vencido e o fotógrafo foi para outro cliente
  perform public._fotografo_troca('public.pp_vaga(bigint,boolean)', 'jetski_cortesia into p from pedidos where id = pid;', 'jetski_cortesia, fotografo into p from pedidos where id = pid;');
  perform public._fotografo_troca('public.pp_vaga(bigint,boolean)', '  if exists (select 1 from pedidos o join pagamentos_asaas a on a.pedido = o.id',
    $q$  if p.fotografo is not null
     and not exists (select 1 from fotografo_dias d where d.pedido_id = pid and d.removido_em is null)
     and (not exists (select 1 from fotografos f where f.id = p.fotografo and f.ativo)
          or exists (select 1 from fotografo_dias d where d.fotografo = p.fotografo and d.data = p.data and d.removido_em is null)) then
    return 'fotografo';
  end if;
  if exists (select 1 from pedidos o join pagamentos_asaas a on a.pedido = o.id$q$);
end $$;
drop function if exists public._fotografo_troca(text, text, text);

-- registro de auditoria (mesma função dos pedidos), se existir
do $$ begin
  if exists (select 1 from pg_proc where proname = '_auditar' and pronamespace = 'public'::regnamespace) then
    execute 'create or replace trigger zz_auditar after insert or update or delete on public.fotografos for each row execute function public._auditar()';
    execute 'create or replace trigger zz_auditar after insert or update or delete on public.fotografo_dias for each row execute function public._auditar()';
  end if;
end $$;
