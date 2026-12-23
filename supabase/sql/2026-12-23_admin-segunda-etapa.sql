-- publicar: auto
-- Segunda etapa na conta de administrador (Rodrigo 2026-12-23: Face ID no celular, código no e-mail no computador).
-- A senha sozinha deixa de dar poder de administrador: cada login precisa ser confirmado uma vez
-- (código de 6 dígitos no e-mail, ou aparelho de confiança liberado pelo Face ID no app).
-- A conferência é feita AQUI no banco (e_admin) e nas funções do servidor (admin_passa), não só na tela.
-- Nasceu desligada; LIGADA em 2026-12-23 a pedido do Rodrigo (obrigatória), mantendo os logins que já estavam abertos.
-- Nasce DESLIGADA (admin_2fa_cfg.ligado = false): nada muda até o administrador ligar pelo painel,
-- e ele só consegue ligar de um login já confirmado (prova que o e-mail chega).
-- EMERGÊNCIA (conta trancada): update public.admin_2fa_cfg set ligado = false where id = 1;
-- Idempotente.

create table if not exists public.admin_2fa_cfg (
  id int primary key check (id = 1),
  ligado boolean not null default false,
  email text,                         -- e-mail que recebe os códigos, travado ao ligar (trocar o e-mail da conta não desvia o código)
  ligado_em timestamptz,
  atualizado_em timestamptz not null default now()
);
insert into public.admin_2fa_cfg (id, ligado) values (1, false) on conflict (id) do nothing;

create table if not exists public.admin_2fa_sessoes (
  sessao uuid primary key,            -- session_id do login (vem dentro do token, assinado pelo servidor)
  user_id uuid not null references auth.users(id) on delete cascade,
  via text not null check (via in ('email', 'aparelho')),
  criado_em timestamptz not null default now(),
  ate timestamptz not null
);
create index if not exists admin_2fa_sessoes_user on public.admin_2fa_sessoes (user_id);

create table if not exists public.admin_2fa_aparelhos (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  hash text not null unique,          -- sha256 do segredo guardado no cofre do aparelho (o segredo não fica no banco)
  nome text,
  criado_em timestamptz not null default now(),
  usado_em timestamptz,
  revogado_em timestamptz
);

create table if not exists public.admin_2fa_codigos (
  user_id uuid primary key references auth.users(id) on delete cascade,
  hash text not null,                 -- sha256 do código (o código não fica no banco)
  expira timestamptz not null,
  tentativas int not null default 0,
  enviado_em timestamptz not null default now(),
  envios int not null default 1,      -- envios na janela de 1 hora
  janela_em timestamptz not null default now()
);

alter table public.admin_2fa_cfg enable row level security;
alter table public.admin_2fa_sessoes enable row level security;
alter table public.admin_2fa_aparelhos enable row level security;
alter table public.admin_2fa_codigos enable row level security;
revoke all on public.admin_2fa_cfg, public.admin_2fa_sessoes, public.admin_2fa_aparelhos, public.admin_2fa_codigos from public, anon, authenticated;
grant all on public.admin_2fa_cfg, public.admin_2fa_sessoes, public.admin_2fa_aparelhos, public.admin_2fa_codigos to service_role;

-- login atual (session_id do token); nulo se não houver
create or replace function public._admin_2fa_sid() returns uuid
language plpgsql stable set search_path to 'public' as $$
begin
  return nullif(auth.jwt() ->> 'session_id', '')::uuid;
exception when others then return null;
end $$;
revoke all on function public._admin_2fa_sid() from public, anon;
grant execute on function public._admin_2fa_sid() to authenticated, service_role;

-- administrador de verdade = está em admins E (trava desligada OU este login foi confirmado)
create or replace function public.e_admin() returns boolean
language sql stable security definer set search_path to 'public' as $$
  select exists (select 1 from public.admins where user_id = auth.uid())
     and (not coalesce((select c.ligado from public.admin_2fa_cfg c where c.id = 1), false)
          or exists (select 1 from public.admin_2fa_sessoes s
                      where s.sessao = public._admin_2fa_sid() and s.user_id = auth.uid() and s.ate > now()));
$$;

-- a mesma regra para as funções do servidor (edge), que conhecem o usuário e o login pelo token
create or replace function public.admin_passa(u uuid, s uuid) returns boolean
language sql stable security definer set search_path to 'public' as $$
  select exists (select 1 from public.admins where user_id = u)
     and (not coalesce((select c.ligado from public.admin_2fa_cfg c where c.id = 1), false)
          or exists (select 1 from public.admin_2fa_sessoes x where x.sessao = s and x.user_id = u and x.ate > now()));
$$;
revoke all on function public.admin_passa(uuid, uuid) from public, anon, authenticated;
grant execute on function public.admin_passa(uuid, uuid) to service_role;

-- o que a tela precisa saber (a tela só mostra; quem barra é e_admin / admin_passa)
create or replace function public.admin_2fa_estado() returns jsonb
language plpgsql stable security definer set search_path to 'public' as $$
declare lig boolean;
begin
  if auth.uid() is null or not exists (select 1 from admins where user_id = auth.uid()) then
    return jsonb_build_object('admin', false);
  end if;
  lig := coalesce((select ligado from admin_2fa_cfg where id = 1), false);
  return jsonb_build_object('admin', true, 'ligado', lig,
    'ok', exists (select 1 from admin_2fa_sessoes s where s.sessao = _admin_2fa_sid() and s.user_id = auth.uid() and s.ate > now()),
    'aparelhos', (select count(*) from admin_2fa_aparelhos a where a.user_id = auth.uid() and a.revogado_em is null));
end $$;
revoke all on function public.admin_2fa_estado() from public, anon;
grant execute on function public.admin_2fa_estado() to authenticated, service_role;

-- funções e regras que olhavam a tabela admins direto para saber se QUEM CHAMA é administrador: passam a usar e_admin()
do $$
declare r record; d text; n text;
begin
  for r in select p.oid from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
            where ns.nspname = 'public' and p.prokind = 'f'
              and p.proname in ('apagar_consulta', 'bz_cadastro_decidir', 'bz_cadastros_admin', 'recibo_admin') loop
    d := pg_get_functiondef(r.oid);
    n := regexp_replace(d, 'exists\s*\(\s*select\s+1\s+from\s+(public\.)?admins(\s+\w+)?\s+where\s+(\w+\.)?user_id\s*=\s*auth\.uid\(\)\s*\)', 'public.e_admin()', 'gi');
    if n <> d then execute n; end if;
  end loop;
end $$;
alter policy consultas_admin_le on public.consultas using (public.e_admin());
alter policy consultas_admin_edita on public.consultas using (public.e_admin()) with check (public.e_admin());

-- conta fictícia usada no teste da troca de senha (revisão de segurança 2026-12-23): apaga
delete from auth.users where email = 'teste-seguranca-2312@sem-email.lanchaembuzios.com.br';
