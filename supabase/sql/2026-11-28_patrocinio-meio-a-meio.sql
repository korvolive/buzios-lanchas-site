-- publicar: auto
-- Rodrigo 28/11: patrocínio (Google Ads e Meta) é custo dividido meio a meio:
-- metade da Miss Bardot e metade da Búzios Lanchas (site). Antes o Google Ads entrava como "geral".
-- Novo grupo 'meio' em lucro_gastos; o painel (aba Lucro) divide o valor entre os dois blocos.
-- Idempotente.

alter table public.lucro_gastos drop constraint if exists lucro_gastos_grupo_check;
alter table public.lucro_gastos add constraint lucro_gastos_grupo_check
  check (grupo = any (array['lancha', 'site', 'geral', 'meio']));

-- tudo que já foi gravado de patrocínio passa a ser meio a meio
update public.lucro_gastos set grupo = 'meio'
 where nome in ('Google Ads', 'Meta Ads') and grupo <> 'meio';

-- gasto diário do Google (VPS, chave só lá) agora grava como meio a meio
create or replace function public.gravar_gasto_google(p_chave text, p_data date, p_valor numeric)
returns text language plpgsql security definer set search_path to 'public' as $function$
begin
  if p_chave is null or length(p_chave) < 32 or length(p_chave) > 128
     or encode(extensions.digest(p_chave, 'sha256'), 'hex') <> 'db653a7df613613064851a7caf1a88b363ef747ac97d6bb6ba8aa33140ad71d3' then
    perform pg_sleep(0.5); raise exception 'chave';
  end if;
  if p_data is null or p_data > (now() at time zone 'America/Sao_Paulo')::date or p_data < (now() at time zone 'America/Sao_Paulo')::date - 60 then raise exception 'data'; end if;
  if p_valor is null or p_valor < 0 or p_valor > 5000 then raise exception 'valor'; end if;
  insert into lucro_gastos (data, nome, grupo, valor, origem) values (p_data, 'Google Ads', 'meio', round(p_valor, 2), 'diretor')
  on conflict (data, nome) do update set valor = excluded.valor, origem = 'diretor', grupo = 'meio';
  return 'ok';
end $function$;
revoke all on function public.gravar_gasto_google(text, date, numeric) from public;
grant execute on function public.gravar_gasto_google(text, date, numeric) to anon, authenticated;

-- mesmo esquema para a Meta (Instagram), mesma chave da VPS
create or replace function public.gravar_gasto_meta(p_chave text, p_data date, p_valor numeric)
returns text language plpgsql security definer set search_path to 'public' as $function$
begin
  if p_chave is null or length(p_chave) < 32 or length(p_chave) > 128
     or encode(extensions.digest(p_chave, 'sha256'), 'hex') <> 'db653a7df613613064851a7caf1a88b363ef747ac97d6bb6ba8aa33140ad71d3' then
    perform pg_sleep(0.5); raise exception 'chave';
  end if;
  if p_data is null or p_data > (now() at time zone 'America/Sao_Paulo')::date or p_data < (now() at time zone 'America/Sao_Paulo')::date - 60 then raise exception 'data'; end if;
  if p_valor is null or p_valor < 0 or p_valor > 5000 then raise exception 'valor'; end if;
  insert into lucro_gastos (data, nome, grupo, valor, origem) values (p_data, 'Meta Ads', 'meio', round(p_valor, 2), 'diretor')
  on conflict (data, nome) do update set valor = excluded.valor, origem = 'diretor', grupo = 'meio';
  return 'ok';
end $function$;
revoke all on function public.gravar_gasto_meta(text, date, numeric) from public;
grant execute on function public.gravar_gasto_meta(text, date, numeric) to anon, authenticated;
