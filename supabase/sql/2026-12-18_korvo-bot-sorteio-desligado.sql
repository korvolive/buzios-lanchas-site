-- publicar: auto
-- 18/12/2026 - Desliga SO o sorteio automatico do bot do Telegram (Rodrigo: o sorteio agora e do Ninho,
-- korvoforex.com/membros). O bot continua respondendo normalmente. Nao mexe no n8n.
-- Como funciona: korvo_crew_api passa a responder 'ja_iniciado' no sorteio_iniciar quando
-- korvo_crew_config.sorteio_desligado = true; o no "Sorteio do Mes" do n8n entao pula em silencio.
-- Idempotente: se a funcao ja tem o desvio, nao troca de novo; o backup guarda so a versao original.
-- Para religar: update korvo_crew_config set valor = 'false'::jsonb where chave = 'sorteio_desligado';
do $do$
declare d text;
begin
  select pg_get_functiondef('public.korvo_crew_api(text,text,jsonb)'::regprocedure) into d;
  insert into public.korvo_crew_config (chave, valor)
    values ('backup_fn_korvo_crew_api_20261218', to_jsonb(d))
    on conflict (chave) do nothing;

  if position('sorteio_desligado' in d) = 0 then
    d := regexp_replace(
      d,
      $x$(elsif p_op = 'sorteio_iniciar' then)(\s+)(insert into korvo_crew_sorteios)$x$,
      $x$\1\2if coalesce((select valor from korvo_crew_config where chave = 'sorteio_desligado')::text, 'false') = 'true' then return jsonb_build_object('ok', false, 'motivo', 'ja_iniciado'); end if;\2\3$x$
    );
    if position('sorteio_desligado' in d) = 0 then
      raise exception 'trecho do sorteio_iniciar nao encontrado, nada mudou';
    end if;
    execute d;  -- create or replace mantem os grants existentes (anon usado pelo n8n continua)
  end if;

  grant execute on function public.korvo_crew_api(text, text, jsonb) to service_role;

  insert into public.korvo_crew_config (chave, valor) values ('sorteio_desligado', 'true'::jsonb)
    on conflict (chave) do update set valor = excluded.valor, atualizado = now();
end
$do$;
