-- publicar: auto
-- Rodrigo 2026-12-27: aviso ao administrador (push no app e no iPhone) a CADA leitura do QR code/link de um parceiro ou vendedor,
-- não só no cadastro. "Leitura" = linha nova 'abriu' em public.vendedor_funil (uma por aparelho e vendedor: funil_vendedor já
-- grava com on conflict do nothing; o site não conta robô, equipe nem cliente logado). O trigger chama a função
-- aviso-cadastro-vendedor {acao:"leitura", id}; a função marca vendedor_funil.aviso_em antes de mandar (nunca duas vezes).
-- Trava contra abuso: no máximo 30 avisos de leitura por hora. Nada vai ao cliente nem ao vendedor. Nunca atrapalha o site. Idempotente.

alter table public.vendedor_funil add column if not exists aviso_em timestamptz;

create or replace function public.tg_aviso_leitura_qr() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.etapa <> 'abriu' then return null; end if;
  begin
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
drop trigger if exists zz_aviso_leitura_qr on public.vendedor_funil;
create trigger zz_aviso_leitura_qr after insert on public.vendedor_funil
  for each row execute function public.tg_aviso_leitura_qr();
