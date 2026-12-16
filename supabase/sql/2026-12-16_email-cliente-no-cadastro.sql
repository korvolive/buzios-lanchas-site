-- publicar: auto
-- 16/12/2026 (Rodrigo: "todos emails tem que entrar pro cadastro do cliente"). Caso Hugo Agorreca (pedido 282): o Lucas gravou o
-- e-mail no convite depois do sinal pago, mas a conta do cliente (login interno wa<tel>@sem-email) ficou sem o e-mail no cadastro.
-- Agora todo e-mail de convite vai para o cadastro da conta ligada ao passeio, como user_metadata.email_informado
-- (o mesmo campo que o Painel > Usuários mostra e que a conferência de contas repetidas usa).
-- NUNCA vira login: auth.users.email continua como está. Só anota em conta com login interno (@sem-email) e sem e-mail anotado;
-- conta com e-mail de verdade (Google etc.) ou com outro e-mail já anotado fica como está. Conta da equipe nunca recebe.
-- Os gatilhos nunca travam convite, pedido ou reserva: erro é engolido.

create or replace function public._anotar_email_conta(p_uid uuid, p_email text)
returns boolean language plpgsql security definer set search_path to 'public', 'auth' as $f$
declare em text := nullif(lower(btrim(coalesce(p_email, ''))), '');
begin
  if p_uid is null or em is null or length(em) > 200 or em !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'
     or em ilike '%@sem-email.lanchaembuzios.com.br' then return false; end if;
  if public.e_equipe(p_uid) or exists (select 1 from public.papeis_painel pp where pp.user_id = p_uid) then return false; end if;
  update auth.users u
     set raw_user_meta_data = coalesce(u.raw_user_meta_data, '{}'::jsonb) || jsonb_build_object('email_informado', em)
   where u.id = p_uid
     and u.email ilike '%@sem-email.lanchaembuzios.com.br'
     and nullif(btrim(coalesce(u.raw_user_meta_data->>'email_informado', '')), '') is null;
  return found;
end $f$;
revoke all on function public._anotar_email_conta(uuid, text) from public, anon, authenticated;
grant execute on function public._anotar_email_conta(uuid, text) to service_role;

-- e-mail do convite (o mais novo de verdade) para todas as contas ligadas a uma reserva
create or replace function public._anotar_email_reserva(p_bid bigint)
returns int language plpgsql security definer set search_path to 'public', 'auth' as $f$
declare em text; u uuid; n int := 0;
begin
  if p_bid is null then return 0; end if;
  select lower(btrim(c.email)) into em from public.convites c
   where c.bloqueio_id = p_bid and nullif(btrim(coalesce(c.email, '')), '') is not null
     and c.email not ilike '%@sem-email.lanchaembuzios.com.br'
   order by c.id desc limit 1;
  if em is null then return 0; end if;
  for u in select p.cliente from public.pedidos p where p.bloqueio_id = p_bid and p.cliente is not null
           union select a.cliente_conta from public.anotacoes a where a.bloqueio_id = p_bid and a.cliente_conta is not null loop
    if public._anotar_email_conta(u, em) then n := n + 1; end if;
  end loop;
  return n;
end $f$;
revoke all on function public._anotar_email_reserva(bigint) from public, anon, authenticated;
grant execute on function public._anotar_email_reserva(bigint) to service_role;

create or replace function public._tg_email_cadastro()
returns trigger language plpgsql security definer set search_path to 'public', 'auth' as $f$
begin
  begin
    if tg_table_name = 'convites' then perform public._anotar_email_reserva(new.bloqueio_id);
    elsif tg_table_name = 'pedidos' and new.cliente is not null then perform public._anotar_email_reserva(new.bloqueio_id);
    elsif tg_table_name = 'anotacoes' and new.cliente_conta is not null then perform public._anotar_email_reserva(new.bloqueio_id);
    end if;
  exception when others then null;
  end;
  return null;
end $f$;
revoke all on function public._tg_email_cadastro() from public, anon, authenticated;

drop trigger if exists zz_email_cadastro on public.convites;
create trigger zz_email_cadastro after insert or update of email, bloqueio_id on public.convites
  for each row execute function public._tg_email_cadastro();
drop trigger if exists zz_email_cadastro on public.pedidos;
create trigger zz_email_cadastro after insert or update of cliente, bloqueio_id on public.pedidos
  for each row execute function public._tg_email_cadastro();
drop trigger if exists zz_email_cadastro on public.anotacoes;
create trigger zz_email_cadastro after insert or update of cliente_conta on public.anotacoes
  for each row execute function public._tg_email_cadastro();

-- clientes que já ficaram sem o e-mail no cadastro (16/12: só o Hugo, pedido 282)
do $d$
declare b bigint;
begin
  for b in select distinct c.bloqueio_id from public.convites c
            where c.bloqueio_id is not null and nullif(btrim(coalesce(c.email, '')), '') is not null
              and c.email not ilike '%@sem-email.lanchaembuzios.com.br' loop
    perform public._anotar_email_reserva(b);
  end loop;
end $d$;
