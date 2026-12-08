-- publicar: auto
-- 08/12/2026 (Rodrigo: "sim" para o painel mandar publicar o site na hora em que uma lancha é salva).
-- Antes o site dependia da verificação agendada do GitHub (deploy.yml, "*/10"), mas o GitHub só roda 2 a 4 por dia:
-- a Blue Jack ligada no painel às 12:46 ficou fora do site até a publicação manual.
-- Agora: qualquer mudança em lanchas, precos, fotos ou lanchas_ia marca o site como "pendente"; o pg_cron, a cada minuto,
-- chama a função publicar-site quando a última mudança tem mais de 1 minuto (junta vários salvamentos seguidos num envio só).
-- A função dispara o deploy.yml no modo "auto" (só publica se o banco mudou de verdade em relação ao site).
-- Idempotente.

create table if not exists public.site_publicacao (
  id int primary key default 1 check (id = 1),
  pendente_desde timestamptz,
  ultima_mudanca timestamptz,
  ultimo_disparo timestamptz,
  ultimo_status text,
  token_expira text
);
alter table public.site_publicacao enable row level security; -- sem políticas: só o servidor lê e escreve
revoke all on public.site_publicacao from anon, authenticated;
insert into public.site_publicacao (id) values (1) on conflict (id) do nothing;

create or replace function public._site_marcar_pendente()
returns trigger language plpgsql security definer set search_path to 'public' as $$
begin
  update public.site_publicacao
     set pendente_desde = coalesce(pendente_desde, now()), ultima_mudanca = now()
   where id = 1;
  return null;
end $$;
revoke all on function public._site_marcar_pendente() from public, anon, authenticated;

do $$
declare t text;
begin
  foreach t in array array['lanchas','precos','fotos','lanchas_ia'] loop
    if to_regclass('public.' || t) is not null then
      execute format('drop trigger if exists site_pendente on public.%I', t);
      execute format('create trigger site_pendente after insert or update or delete on public.%I for each statement execute function public._site_marcar_pendente()', t);
    end if;
  end loop;
end $$;

-- a cada minuto: pendente há mais de 1 min sem mudança nova, e nenhum disparo nos últimos 3 min
select cron.unschedule(jobid) from cron.job where jobname = 'publicar-site';
select cron.schedule('publicar-site', '* * * * *', $cron$
  select net.http_post(
    url := 'https://sqoperylsqcbcjpcrlnp.supabase.co/functions/v1/publicar-site',
    headers := jsonb_build_object('content-type', 'application/json', 'x-chave', c.chave),
    body := '{}'::jsonb, timeout_milliseconds := 20000)
  from public.resgate_config c, public.site_publicacao s
  where c.id = 1 and s.id = 1
    and s.pendente_desde is not null
    and s.ultima_mudanca < now() - interval '1 minute'
    and (s.ultimo_disparo is null or s.ultimo_disparo < now() - interval '3 minutes')
$cron$);
