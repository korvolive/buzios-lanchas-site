-- publicar: auto
-- Segurança 23/12/2026: limite de tentativas de senha no login por celular (função entrar-celular).
-- Cada tentativa de senha grava uma linha; com 10 na última hora para o mesmo número, a função recusa antes de testar a senha.
-- A linha da tentativa que acertou a senha é apagada (quem entra certo não gasta o limite). Só o servidor usa (service_role).
create table if not exists public.login_cel_tentativas (
  id bigint generated always as identity primary key,
  tel text not null,
  em timestamptz not null default now()
);
create index if not exists login_cel_tentativas_tel_em on public.login_cel_tentativas (tel, em);
alter table public.login_cel_tentativas enable row level security;
revoke all on public.login_cel_tentativas from public, anon, authenticated;

-- devolve o id da tentativa, ou null quando o número passou do limite (10 por hora)
create or replace function public.login_cel_tentar(t text)
returns bigint language plpgsql security definer set search_path = public as $$
declare d text := regexp_replace(coalesce(t, ''), '\D', '', 'g'); i bigint;
begin
  if length(d) < 10 or length(d) > 15 then return null; end if;
  perform pg_advisory_xact_lock(hashtext('login_cel:' || d));
  delete from public.login_cel_tentativas where em < now() - interval '1 day';
  if (select count(*) from public.login_cel_tentativas where tel = d and em > now() - interval '1 hour') >= 10 then return null; end if;
  insert into public.login_cel_tentativas (tel) values (d) returning id into i;
  return i;
end $$;
revoke all on function public.login_cel_tentar(text) from public, anon, authenticated;
grant execute on function public.login_cel_tentar(text) to service_role;

-- a tentativa acertou a senha: não conta
create or replace function public.login_cel_acertou(i bigint)
returns void language sql security definer set search_path = public as $$
  delete from public.login_cel_tentativas where id = i;
$$;
revoke all on function public.login_cel_acertou(bigint) from public, anon, authenticated;
grant execute on function public.login_cel_acertou(bigint) to service_role;
