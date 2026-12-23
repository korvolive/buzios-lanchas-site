-- publicar: auto
-- Rodrigo 2026-12-23: quando um cliente concluir o cadastro (ou ficar ligado) pelo link/QR de um vendedor ou parceiro, avisar
-- também o próprio vendedor/parceiro, não só os administradores:
--  1) push no app (função aviso-cadastro-vendedor, junto com o aviso dos administradores);
--  2) no sininho do app, mesmo para quem não ativou os avisos (rpc avisos_cadastro_meus / avisos_cadastro_vistos);
--  3) WhatsApp pelo número oficial SÓ se o vendedor conversou com a gente nas últimas 24 h (mensagem livre, sem modelo, sem custo).
--     Quem manda é a VPS (painel-worker), que é quem sabe a janela de 24 h: rpc avisos_cadastro_wa_fila / avisos_cadastro_wa_marcar
--     (operador do painel). Fora da janela não manda nada: fica só no app.
-- Ao vendedor vai só o primeiro nome do cliente. Um aviso por cliente+vendedor (a fila já é única). Idempotente.

alter table public.avisos_cadastro_vendedor add column if not exists vend_push int;            -- aparelhos do vendedor que receberam o push
alter table public.avisos_cadastro_vendedor add column if not exists vend_visto_em timestamptz; -- vendedor abriu o sininho
alter table public.avisos_cadastro_vendedor add column if not exists vend_wa text;             -- null = falta a VPS ver; enviado / fora_janela / sem_numero / falhou / antigo
alter table public.avisos_cadastro_vendedor add column if not exists vend_wa_em timestamptz;

-- avisos que já existiam antes desta mudança: nada sai agora para o vendedor (nem push, nem WhatsApp, nem número no sininho)
do $$ begin
  if not exists (select 1 from public.avisos_cadastro_vendedor where vend_wa is not null or vend_push is not null or vend_visto_em is not null) then
    update public.avisos_cadastro_vendedor set vend_push = -1, vend_wa = 'antigo', vend_visto_em = now();
  end if;
end $$;

create index if not exists avisos_cadastro_vendedor_vend on public.avisos_cadastro_vendedor (vendedor, criado_em desc);
create index if not exists avisos_cadastro_vendedor_wa on public.avisos_cadastro_vendedor (criado_em) where vend_wa is null;

-- primeiro nome do cliente (nunca sobrenome, telefone ou e-mail)
create or replace function public._primeiro_nome_cliente(p uuid) returns text language sql stable security definer set search_path = public as $$
  select coalesce(nullif(split_part(btrim(coalesce(
    (select nome from public.clientes where user_id = p),
    (select nome from public.perfis where user_id = p), '')), ' ', 1), ''), 'Cliente');
$$;
revoke all on function public._primeiro_nome_cliente(uuid) from public, anon, authenticated;
grant execute on function public._primeiro_nome_cliente(uuid) to service_role;

-- sininho do vendedor/parceiro: cadastros pelo link dele nos últimos 60 dias
create or replace function public.avisos_cadastro_meus()
returns table(id bigint, cliente text, criado_em timestamptz, conta_nova boolean, visto boolean)
language sql stable security definer set search_path = public as $$
  select a.id, public._primeiro_nome_cliente(a.cliente), a.criado_em,
         coalesce(a.criado_em - c.criado_em < interval '6 hours', true), a.vend_visto_em is not null
    from public.avisos_cadastro_vendedor a
    left join public.clientes c on c.user_id = a.cliente
   where auth.uid() is not null and a.vendedor = auth.uid() and a.criado_em > now() - interval '60 days'
   order by a.criado_em desc limit 50;
$$;
revoke all on function public.avisos_cadastro_meus() from public, anon;
grant execute on function public.avisos_cadastro_meus() to authenticated;

create or replace function public.avisos_cadastro_vistos() returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if auth.uid() is null then return 0; end if;
  update public.avisos_cadastro_vendedor set vend_visto_em = now() where vendedor = auth.uid() and vend_visto_em is null;
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function public.avisos_cadastro_vistos() from public, anon;
grant execute on function public.avisos_cadastro_vistos() to authenticated;

-- WhatsApp do vendedor (VPS, operador do painel): o que falta decidir nas últimas 48 h, com o texto pronto.
-- A VPS confere a janela de 24 h do número; dentro dela manda o texto livre, fora marca fora_janela e não manda nada.
create or replace function public.avisos_cadastro_wa_fila()
returns table(id bigint, telefone text, idioma text, texto text)
language plpgsql stable security definer set search_path = public as $$
begin
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false)) then raise exception 'sem permissão'; end if;
  return query
  with f as (
    select a.id, a.cliente, a.vendedor,
           regexp_replace(coalesce(nullif(c.whatsapp, ''), p.telefone, ''), '\D', '', 'g') tel,
           lower(coalesce(u.raw_user_meta_data->>'lang', 'pt')) lg,
           split_part(btrim(coalesce(nullif(c.nome, ''), p.nome, '')), ' ', 1) vnome,
           public._primeiro_nome_cliente(a.cliente) cli
      from public.avisos_cadastro_vendedor a
      left join public.clientes c on c.user_id = a.vendedor
      left join public.perfis p on p.user_id = a.vendedor
      left join auth.users u on u.id = a.vendedor
     where a.vend_wa is null and a.criado_em > now() - interval '48 hours'
     order by a.id limit 20)
  select f.id, f.tel,
         case when f.lg in ('en','es') then f.lg else 'pt' end,
         case when f.lg = 'en' then 'Hi' || coalesce(nullif(' ' || f.vnome, ' '), '') || '! ' || f.cli || ' completed sign-up through your link and is now your client at Búzios Lanchas. Every booking they make on the site goes in your name.'
              when f.lg = 'es' then '¡Hola' || coalesce(nullif(', ' || f.vnome, ', '), '') || '! ' || f.cli || ' completó el registro por tu enlace y ahora es tu cliente en Búzios Lanchas. Cada reserva que haga en el sitio queda a tu nombre.'
              else 'Olá' || coalesce(nullif(', ' || f.vnome, ', '), '') || '! ' || f.cli || ' concluiu o cadastro pelo seu link e agora é seu cliente na Búzios Lanchas. Toda reserva que fizer pelo site fica no seu nome.' end
    from f;
end $$;
revoke all on function public.avisos_cadastro_wa_fila() from public, anon;
grant execute on function public.avisos_cadastro_wa_fila() to authenticated;

create or replace function public.avisos_cadastro_wa_marcar(p_id bigint, p_status text) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false)) then raise exception 'sem permissão'; end if;
  if p_status not in ('enviado', 'fora_janela', 'sem_numero', 'falhou') then raise exception 'status'; end if;
  update public.avisos_cadastro_vendedor set vend_wa = p_status, vend_wa_em = now() where id = p_id and vend_wa is null;
  return found;
end $$;
revoke all on function public.avisos_cadastro_wa_marcar(bigint, text) from public, anon;
grant execute on function public.avisos_cadastro_wa_marcar(bigint, text) to authenticated;
