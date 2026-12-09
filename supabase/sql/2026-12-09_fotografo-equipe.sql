-- publicar: auto
-- Equipe da empresa de fotografia (Rodrigo 2026-12-09).
-- A dona cadastra os fotógrafos dela (nome, WhatsApp e foto opcional; não precisam de conta no app)
-- e escolhe quem vai em cada passeio. Um mesmo fotógrafo não vai em dois passeios no mesmo dia.
-- Quem vê o nome: a empresa, o marinheiro do passeio e o administrador. O cliente continua vendo só a empresa.
-- Idempotente.

create table if not exists public.foto_equipe (
  id bigint generated always as identity primary key,
  fotografo uuid not null references public.fotografos(id) on delete cascade,
  nome text not null check (length(trim(nome)) between 2 and 60),
  whatsapp text,
  foto text,
  ativo boolean not null default true,
  criado_em timestamptz not null default now()
);
create index if not exists foto_equipe_fotografo on public.foto_equipe (fotografo) where ativo;
alter table public.foto_equipe enable row level security;
revoke all on public.foto_equipe from anon, authenticated;

create table if not exists public.foto_quem (
  pedido_id bigint primary key references public.pedidos(id) on delete cascade,
  membro bigint not null references public.foto_equipe(id),
  por uuid,
  em timestamptz not null default now()
);
alter table public.foto_quem enable row level security;
revoke all on public.foto_quem from anon, authenticated;

-- empresa do usuário logado
create or replace function public._foto_minha() returns uuid
language sql stable security definer set search_path = public as $$
  select id from public.fotografos where user_id = auth.uid() limit 1
$$;
revoke all on function public._foto_minha() from public, anon, authenticated;

-- equipe (empresa logada)
create or replace function public.foto_equipe_meus()
returns table (id bigint, nome text, whatsapp text, foto text)
language sql stable security definer set search_path = public as $$
  select e.id, e.nome, e.whatsapp, e.foto from public.foto_equipe e
  where e.fotografo = public._foto_minha() and e.ativo order by e.nome
$$;
revoke all on function public.foto_equipe_meus() from public, anon;
grant execute on function public.foto_equipe_meus() to authenticated;

-- cadastra (p_id null), edita ou tira (p_ativo false) alguém da equipe
create or replace function public.foto_equipe_salvar(p_id bigint, p_nome text, p_wa text default null, p_foto text default null, p_ativo boolean default true)
returns bigint
language plpgsql security definer set search_path = public as $$
declare f uuid := public._foto_minha(); v_id bigint;
begin
  if f is null then raise exception 'SO_FOTOGRAFO'; end if;
  if not coalesce((select empresa from public.fotografos where id = f), false) then raise exception 'SO_EMPRESA'; end if;
  if p_id is null then
    if length(trim(coalesce(p_nome, ''))) < 2 then raise exception 'NOME'; end if;
    if (select count(*) from public.foto_equipe where fotografo = f and ativo) >= 60 then raise exception 'LIMITE'; end if;
    insert into public.foto_equipe (fotografo, nome, whatsapp, foto)
      values (f, left(trim(p_nome), 60), nullif(left(trim(coalesce(p_wa, '')), 30), ''), nullif(trim(coalesce(p_foto, '')), ''))
      returning id into v_id;
    return v_id;
  end if;
  if not exists (select 1 from public.foto_equipe where id = p_id and fotografo = f) then raise exception 'NAO_E_SEU'; end if;
  if not p_ativo then
    -- sai da equipe: solta os passeios futuros dele (a empresa escolhe outro)
    delete from public.foto_quem q using public.pedidos p
      where q.membro = p_id and p.id = q.pedido_id and p.data >= (now() at time zone 'America/Sao_Paulo')::date;
    update public.foto_equipe set ativo = false where id = p_id;
    return p_id;
  end if;
  if length(trim(coalesce(p_nome, ''))) < 2 then raise exception 'NOME'; end if;
  update public.foto_equipe set nome = left(trim(p_nome), 60), whatsapp = nullif(left(trim(coalesce(p_wa, '')), 30), ''),
    foto = coalesce(nullif(trim(coalesce(p_foto, '')), ''), foto) where id = p_id;
  return p_id;
end $$;
revoke all on function public.foto_equipe_salvar(bigint, text, text, text, boolean) from public, anon;
grant execute on function public.foto_equipe_salvar(bigint, text, text, text, boolean) to authenticated;

-- escolhe quem vai no passeio (p_membro null = ainda não sei)
create or replace function public.foto_quem_definir(p_pedido bigint, p_membro bigint)
returns text
language plpgsql security definer set search_path = public as $$
declare f uuid := public._foto_minha(); p record;
begin
  select id, fotografo, data, status into p from public.pedidos where id = p_pedido;
  if p.id is null then raise exception 'PEDIDO'; end if;
  if not public.e_admin() and (f is null or p.fotografo is distinct from f) then raise exception 'NAO_E_SEU'; end if;
  if p_membro is null then delete from public.foto_quem where pedido_id = p_pedido; return 'ok'; end if;
  if not exists (select 1 from public.foto_equipe where id = p_membro and fotografo = p.fotografo and ativo) then raise exception 'MEMBRO'; end if;
  if exists (select 1 from public.foto_quem q join public.pedidos o on o.id = q.pedido_id
             where q.membro = p_membro and q.pedido_id <> p_pedido and o.data = p.data and o.status in ('aprovado', 'pendente')) then
    raise exception 'MEMBRO_OCUPADO';
  end if;
  insert into public.foto_quem (pedido_id, membro, por) values (p_pedido, p_membro, auth.uid())
    on conflict (pedido_id) do update set membro = excluded.membro, por = excluded.por, em = now();
  return 'ok';
end $$;
revoke all on function public.foto_quem_definir(bigint, bigint) from public, anon;
grant execute on function public.foto_quem_definir(bigint, bigint) to authenticated;

-- quem vai em cada passeio da empresa logada
create or replace function public.foto_quem_meus()
returns table (pedido bigint, membro bigint)
language sql stable security definer set search_path = public as $$
  select q.pedido_id, q.membro from public.foto_quem q join public.pedidos p on p.id = q.pedido_id
  where p.fotografo = public._foto_minha()
$$;
revoke all on function public.foto_quem_meus() from public, anon;
grant execute on function public.foto_quem_meus() to authenticated;

-- administrador: quem vai nos pedidos listados
create or replace function public.foto_quem_ver(p_ids bigint[])
returns table (pedido bigint, nome text, whatsapp text)
language sql stable security definer set search_path = public as $$
  select q.pedido_id, e.nome, e.whatsapp from public.foto_quem q join public.foto_equipe e on e.id = q.membro
  where public.e_admin() and q.pedido_id = any(p_ids)
$$;
revoke all on function public.foto_quem_ver(bigint[]) from public, anon;
grant execute on function public.foto_quem_ver(bigint[]) to authenticated;

-- marinheiro: fotógrafo que embarca nos passeios que ele vê (mesmo filtro de passeios_marinheiro_v2).
-- Empresa sem escolha ainda: mostra a empresa e falta = true.
create or replace function public.fotografo_marinheiro()
returns table (bid bigint, nome text, whatsapp text, empresa text, falta boolean)
language sql stable security definer set search_path = public as $$
  select m.id, coalesce(e.nome, case when f.empresa then null else f.nome end),
         coalesce(e.whatsapp, f.whatsapp), case when f.empresa then f.nome end,
         (f.empresa and e.id is null)
  from public.passeios_marinheiro_v2() m
  join public.pedidos p on p.bloqueio_id = m.id and p.status = 'aprovado' and p.fotografo is not null
  join public.fotografos f on f.id = p.fotografo
  left join public.foto_quem q on q.pedido_id = p.id
  left join public.foto_equipe e on e.id = q.membro
$$;
revoke all on function public.fotografo_marinheiro() from public, anon;
grant execute on function public.fotografo_marinheiro() to authenticated;
