-- publicar: auto
-- 20/12/2026 (caso Paula): quem criou a conta pelo botão do Google nunca escolheu senha. Ao tentar entrar com e-mail e senha,
-- o app dizia só "E-mail ou senha incorretos". Esta função diz ao servidor (cadastro-whatsapp, acao conta_google) se o e-mail
-- é de uma conta do Google que ainda não tem senha (quem criou senha depois, pelo Esqueci minha senha, sai da regra), para o app mostrar "Toque em Entrar com Google". Só o servidor executa. Idempotente.
create or replace function public._conta_so_google(e text)
returns boolean language sql stable security definer set search_path = public, auth as $$
  select exists (
    select 1 from auth.users u
     where lower(u.email) = lower(trim(e))
       and coalesce(u.encrypted_password, '') = ''
       and exists (select 1 from auth.identities i where i.user_id = u.id and i.provider = 'google'));
$$;
revoke all on function public._conta_so_google(text) from public, anon, authenticated;
grant execute on function public._conta_so_google(text) to service_role;
