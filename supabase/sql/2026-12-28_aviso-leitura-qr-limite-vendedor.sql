-- publicar: auto
-- Revisão diária 27/12: o aviso de leitura do QR (2026-12-27_aviso-leitura-qr-vendedor.sql) podia ser disparado em série por qualquer um
-- (funil_vendedor com sid aleatório) e, passando de 30 linhas por hora no total, calava os avisos de leituras de verdade.
-- Agora: no máximo 5 avisos por hora POR vendedor (série falsa num código só cala aquele código) e o teto de 30 por hora no total continua.
-- Também tira a execução direta de duas funções de trigger recriadas em 27/12 (higiene; trigger não é chamado direto). Idempotente.

create or replace function public.tg_aviso_leitura_qr() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.etapa <> 'abriu' then return null; end if;
  begin
    if (select count(*) from public.vendedor_funil where etapa = 'abriu' and vendedor = new.vendedor
          and criado_em > now() - interval '1 hour') > 5 then return null; end if;
    if (select count(*) from public.vendedor_funil where etapa = 'abriu' and criado_em > now() - interval '1 hour') > 30 then return null; end if;
    perform net.http_post(url := 'https://sqoperylsqcbcjpcrlnp.supabase.co/functions/v1/aviso-cadastro-vendedor',
      headers := jsonb_build_object('content-type','application/json','x-chave',chave),
      body := jsonb_build_object('acao','leitura','id',new.id), timeout_milliseconds := 30000)
    from public.resgate_config where id = 1 and chave is not null;
  exception when others then null;
  end;
  return null;
end $$;
revoke all on function public.tg_aviso_leitura_qr() from public, anon, authenticated;

revoke execute on function public.liga_lead_vendedor() from public, anon, authenticated;
revoke execute on function public.tg_anotacao_lead() from public, anon, authenticated;
