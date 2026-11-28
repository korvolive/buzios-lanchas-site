-- publicar: auto
-- Rodrigo 28/11: o gasto diário de patrocínio da Meta (Instagram) entra como custo na aba Lucro,
-- igual ao Google Ads: grupo 'geral', uma linha por dia ("Meta Ads"), mesma chave da VPS.
-- Idempotente.
create or replace function public.gravar_gasto_meta(p_chave text, p_data date, p_valor numeric)
returns text language plpgsql security definer set search_path to 'public' as $function$
begin
  if p_chave is null or length(p_chave) < 32 or length(p_chave) > 128
     or encode(extensions.digest(p_chave, 'sha256'), 'hex') <> 'db653a7df613613064851a7caf1a88b363ef747ac97d6bb6ba8aa33140ad71d3' then
    perform pg_sleep(0.5); raise exception 'chave';
  end if;
  if p_data is null or p_data > (now() at time zone 'America/Sao_Paulo')::date or p_data < (now() at time zone 'America/Sao_Paulo')::date - 60 then raise exception 'data'; end if;
  if p_valor is null or p_valor < 0 or p_valor > 5000 then raise exception 'valor'; end if;
  insert into lucro_gastos (data, nome, grupo, valor, origem) values (p_data, 'Meta Ads', 'geral', round(p_valor, 2), 'diretor')
  on conflict (data, nome) do update set valor = excluded.valor, origem = 'diretor', grupo = 'geral';
  return 'ok';
end $function$;
revoke all on function public.gravar_gasto_meta(text, date, numeric) from public;
grant execute on function public.gravar_gasto_meta(text, date, numeric) to anon, authenticated;
