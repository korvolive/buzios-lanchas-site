-- publicar: auto
-- Avaliação da lancha certa (Rodrigo 25/12/2026): a página /avaliar-google/?r=<passeio>&k=<chave> pede primeiro as estrelas
-- da lancha do passeio (1 toque, sem login) e depois abre o Google para TODOS, dê a nota que der (o Google proíbe filtrar).
-- A nota fica ligada ao passeio (bloqueio) e aparece na hora na página da lancha. Uma avaliação por passeio (pode corrigir
-- em até 60 dias). A chave aleatória por passeio impede avaliar passeio dos outros só trocando o número.
-- Idempotente.

create table if not exists public.avaliacao_chaves (
  bloqueio_id bigint primary key references public.bloqueios(id) on delete cascade,
  chave text not null unique default encode(extensions.gen_random_bytes(9), 'hex'),
  criado_em timestamptz not null default now()
);
alter table public.avaliacao_chaves enable row level security; -- sem política: só o servidor lê

create table if not exists public.avaliacoes_passeio (
  bloqueio_id bigint primary key references public.bloqueios(id) on delete cascade,
  lancha text not null,
  nota int not null check (nota between 1 and 5),
  texto text check (texto is null or char_length(texto) <= 600),
  autor text not null default '',
  data_passeio date,
  oculta boolean not null default false,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);
alter table public.avaliacoes_passeio enable row level security;
create index if not exists avaliacoes_passeio_lancha on public.avaliacoes_passeio (lancha) where not oculta;
drop policy if exists avaliacoes_passeio_admin on public.avaliacoes_passeio;
create policy avaliacoes_passeio_admin on public.avaliacoes_passeio for all to authenticated
  using (public.e_admin()) with check (public.e_admin());

-- chave do passeio (o servidor da VPS monta o link). Cria na primeira vez.
create or replace function public.avaliacao_chave(b bigint)
returns text language plpgsql security definer set search_path to 'public' as $$
declare k text;
begin
  select chave into k from public.avaliacao_chaves where bloqueio_id = b;
  if k is null then
    if not exists (select 1 from public.bloqueios where id = b) then return null; end if;
    insert into public.avaliacao_chaves (bloqueio_id) values (b) on conflict (bloqueio_id) do nothing;
    select chave into k from public.avaliacao_chaves where bloqueio_id = b;
  end if;
  return k;
end $$;
revoke all on function public.avaliacao_chave(bigint) from public, anon, authenticated;
grant execute on function public.avaliacao_chave(bigint) to service_role;

-- passeio válido para avaliar: chave certa, passeio aconteceu, até 60 dias depois
create or replace function public._avaliacao_passeio_por_chave(r bigint, k text)
returns bigint language sql stable security definer set search_path to 'public' as $$
  select b.id from public.avaliacao_chaves c
    join public.bloqueios b on b.id = c.bloqueio_id
    join public.realizados re on re.bloqueio_id = b.id and re.aconteceu
   where c.bloqueio_id = r and c.chave = k and k ~ '^[0-9a-f]{18}$'
     and b.data <= current_date and b.data >= current_date - 60
$$;
revoke all on function public._avaliacao_passeio_por_chave(bigint, text) from public, anon, authenticated;

-- o que a página mostra: nome da lancha, primeiro nome do cliente e a nota já dada (se já avaliou)
create or replace function public.avaliacao_info(r bigint, k text)
returns table(lancha text, nome_lancha text, cliente text, nota int, texto text)
language sql stable security definer set search_path to 'public' as $$
  select b.lancha, coalesce(nullif(l.nome, ''), b.lancha),
         split_part(btrim(coalesce(nullif(btrim(a.cliente), ''), cl.nome, '')), ' ', 1),
         ap.nota, ap.texto
    from public.bloqueios b
    left join public.lanchas l on l.slug = b.lancha
    left join public.anotacoes a on a.bloqueio_id = b.id
    left join public.clientes cl on cl.user_id = a.cliente_conta
    left join public.avaliacoes_passeio ap on ap.bloqueio_id = b.id
   where b.id = public._avaliacao_passeio_por_chave(r, k)
$$;
revoke all on function public.avaliacao_info(bigint, text) from public;
grant execute on function public.avaliacao_info(bigint, text) to anon, authenticated, service_role;

-- grava (ou corrige) a nota do passeio. Autor = primeiro nome + inicial do sobrenome, montado aqui (não vem da tela).
create or replace function public.avaliar_passeio(r bigint, k text, nota int, texto text default null)
returns boolean language plpgsql security definer set search_path to 'public' as $$
declare b bigint; nm text; aut text; tx text;
begin
  b := public._avaliacao_passeio_por_chave(r, k);
  if b is null or nota is null or nota < 1 or nota > 5 then return false; end if;
  tx := nullif(btrim(regexp_replace(coalesce(texto, ''), '[[:cntrl:]]+', ' ', 'g')), '');
  if tx is not null then tx := left(tx, 600); end if;
  select btrim(coalesce(nullif(btrim(a.cliente), ''), cl.nome, '')) into nm
    from public.anotacoes a left join public.clientes cl on cl.user_id = a.cliente_conta where a.bloqueio_id = b;
  nm := regexp_replace(coalesce(nm, ''), '\s+', ' ', 'g');
  aut := split_part(nm, ' ', 1);
  if position(' ' in nm) > 0 then aut := aut || ' ' || upper(left(split_part(nm, ' ', array_length(string_to_array(nm, ' '), 1)), 1)) || '.'; end if;
  insert into public.avaliacoes_passeio (bloqueio_id, lancha, nota, texto, autor, data_passeio)
    select b, x.lancha, nota, tx, coalesce(nullif(aut, ''), 'Cliente'), x.data from public.bloqueios x where x.id = b
  on conflict (bloqueio_id) do update set nota = excluded.nota, texto = excluded.texto, atualizado_em = now();
  return true;
end $$;
revoke all on function public.avaliar_passeio(bigint, text, int, text) from public;
grant execute on function public.avaliar_passeio(bigint, text, int, text) to anon, authenticated, service_role;

-- avaliações que o site mostra (sem o número do passeio)
create or replace function public.avaliacoes_passeio_site(l text default null)
returns table(lancha text, autor text, nota int, texto text, data date)
language sql stable security definer set search_path to 'public' as $$
  select ap.lancha, ap.autor, ap.nota, ap.texto, coalesce(ap.data_passeio, ap.criado_em::date)
    from public.avaliacoes_passeio ap
   where not ap.oculta and (l is null or ap.lancha = l)
   order by ap.criado_em desc limit 2000
$$;
revoke all on function public.avaliacoes_passeio_site(text) from public;
grant execute on function public.avaliacoes_passeio_site(text) to anon, authenticated, service_role;
