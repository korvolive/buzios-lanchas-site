-- publicar: auto
-- Contas repetidas do mesmo cliente (Rodrigo 05/12/2026, caso Maria Joy Galles: "não vai acontecer de novo, né?").
-- contas_repetidas(): pares (conta extra, conta principal) do mesmo cliente:
--   email_informado: conta com e-mail X e conta do WhatsApp (sem-email) que tem X anotado;
--   convite_telefone: conta do convite por e-mail (sem cadastro) cujo convite tem o telefone de outra conta com cadastro;
--   mesmo_telefone: dois cadastros de cliente com o mesmo número.
-- juntar_contas_vazias(): todo dia 22:15 (Brasília) apaga a conta extra quando ela está vazia (nunca entrou, sem cadastro,
--   pedido, passeio, conversa, cupom, crédito, avaliação, Asaas, equipe) e grava em saude_checagens (origem contas-repetidas).
-- revisao_dados() (revisão diária 22:30) ganha: cliente_repetido (média, a conta extra tem coisa dentro: juntar à mão)
--   e contas_juntadas (baixa, o que a rotina juntou nas últimas 26 h). Idempotente.

create or replace function public._conta_vazia(u uuid)
 returns boolean language sql stable security definer set search_path to 'public', 'auth'
as $$
  select exists (select 1 from auth.users x where x.id = u and x.last_sign_in_at is null)
     and not exists (select 1 from public.clientes where user_id = u)
     and not exists (select 1 from public.perfis where user_id = u)
     and not exists (select 1 from public.pedidos where cliente = u)
     and not exists (select 1 from public.anotacoes where cliente_conta = u)
     and not exists (select 1 from public.conversas where cliente = u)
     and not exists (select 1 from public.cupons where cliente = u)
     and not exists (select 1 from public.creditos where cliente = u)
     and not exists (select 1 from public.avaliacoes where cliente = u)
     and not exists (select 1 from public.asaas_clientes where user_id = u)
     and not exists (select 1 from public.admins where user_id = u)
     and not exists (select 1 from public.papeis_painel where user_id = u)
     and not public.e_equipe(u);
$$;

create or replace function public.contas_repetidas()
 returns table(extra uuid, principal uuid, motivo text, vazia boolean)
 language sql stable security definer set search_path to 'public', 'auth'
as $$
  with pares as (
    -- e-mail de uma conta anotado na conta do WhatsApp de outra
    select case when public._conta_vazia(x.id) or not public._conta_vazia(w.id) then x.id else w.id end extra,
           case when public._conta_vazia(x.id) or not public._conta_vazia(w.id) then w.id else x.id end principal,
           'email_informado' motivo
      from auth.users x join auth.users w
        on w.email like '%@sem-email.lanchaembuzios.com.br'
       and lower(w.raw_user_meta_data->>'email_informado') = lower(x.email) and w.id <> x.id
     where x.email not like '%@sem-email.lanchaembuzios.com.br'
    union
    -- conta do convite por e-mail sem cadastro, e o telefone do convite já tem conta com cadastro
    select x.id, c.user_id, 'convite_telefone'
      from auth.users x
      join public.convites v on lower(v.email) = lower(x.email) and length(coalesce(v.tel_dig, '')) >= 10
      join public.clientes c on public._dig(c.whatsapp) = v.tel_dig and c.user_id <> x.id
     where x.email not like '%@sem-email.lanchaembuzios.com.br'
       and not exists (select 1 from public.clientes c2 where c2.user_id = x.id)
    union
    -- dois cadastros com o mesmo número: a mais nova é a extra
    select b.user_id, a.user_id, 'mesmo_telefone'
      from public.clientes a join public.clientes b
        on public._dig(a.whatsapp) = public._dig(b.whatsapp) and length(public._dig(a.whatsapp)) >= 10
       and (b.criado_em, b.user_id::text) > (a.criado_em, a.user_id::text)
  )
  select distinct on (p.extra) p.extra, p.principal, p.motivo, public._conta_vazia(p.extra)
    from pares p
   where not public.e_equipe(p.extra) and not public.e_equipe(p.principal)
     and (coalesce(auth.role(), '') = 'service_role' or session_user in ('postgres', 'supabase_admin') or public.e_admin())
   order by p.extra, p.motivo;
$$;

create or replace function public.juntar_contas_vazias()
 returns integer language plpgsql security definer set search_path to 'public', 'auth'
as $$
declare r record; n int := 0; itens jsonb := '[]'::jsonb;
begin
  if coalesce(auth.role(), '') <> 'service_role' and current_user not in ('postgres', 'service_role', 'supabase_admin') then raise exception 'Sem acesso'; end if;
  for r in select c.extra, c.principal, c.motivo, x.email from public.contas_repetidas() c join auth.users x on x.id = c.extra where c.vazia loop
    if not public._conta_vazia(r.extra) then continue; end if;
    -- o e-mail da conta extra fica anotado na principal (sem confirmar), como no link do WhatsApp
    update auth.users set raw_user_meta_data = coalesce(raw_user_meta_data, '{}'::jsonb) || jsonb_build_object('email_informado', lower(r.email))
     where id = r.principal and email like '%@sem-email.lanchaembuzios.com.br' and coalesce(raw_user_meta_data->>'email_informado', '') = ''
       and r.email not like '%@sem-email.lanchaembuzios.com.br';
    delete from public.numeros_conta where user_id = r.extra;
    delete from auth.users where id = r.extra;
    n := n + 1;
    itens := itens || jsonb_build_object('extra', r.extra, 'principal', r.principal, 'motivo', r.motivo);
  end loop;
  if n > 0 then insert into public.saude_checagens (origem, ok, itens) values ('contas-repetidas', true, itens); end if;
  return n;
end $$;

revoke all on function public._conta_vazia(uuid) from public, anon, authenticated;
revoke all on function public.contas_repetidas() from public, anon, authenticated;
revoke all on function public.juntar_contas_vazias() from public, anon, authenticated;
grant execute on function public._conta_vazia(uuid) to service_role;
grant execute on function public.contas_repetidas() to service_role, authenticated; -- só devolve linhas para admin
grant execute on function public.juntar_contas_vazias() to service_role;

-- 22:15 em Brasília (01:15 UTC), antes da revisão diária
select cron.unschedule('contas-repetidas') where exists (select 1 from cron.job where jobname = 'contas-repetidas');
select cron.schedule('contas-repetidas', '15 1 * * *', 'select public.juntar_contas_vazias()');

-- revisão diária: duas linhas novas no revisao_dados()
do $do$
declare def text; novo text;
begin
  def := pg_get_functiondef('public.revisao_dados'::regproc);
  if position('cliente_repetido' in def) > 0 then return; end if;
  novo := replace(def, E'\n)\nselect x.g, x.t, x.ref, x.d from', E'
union all
select ''media'', ''cliente_repetido'', cr.extra::text, cr.motivo||'': conta extra com dados, juntar com ''||cr.principal::text
  from public.contas_repetidas() cr where not cr.vazia
union all
select ''baixa'', ''contas_juntadas'', (i->>''extra''), ''conta vazia repetida apagada (''||(i->>''motivo'')||''), ficou ''||(i->>''principal'')
  from public.saude_checagens s, jsonb_array_elements(s.itens) i
 where s.origem = ''contas-repetidas'' and s.em > now() - interval ''26 hours''
)
select x.g, x.t, x.ref, x.d from');
  if novo = def then raise exception 'revisao_dados: ponto de inserção não encontrado'; end if;
  execute novo;
end $do$;

-- Painel › Usuários mostra o e-mail do cliente (Rodrigo 05/12: "não aparece o e-mail de ninguém"): a conta criada pelo
-- link do WhatsApp tem e-mail interno (sem-email) e o e-mail que o cliente deu fica em email_informado. Nova coluna email_inf.
drop function if exists public.lista_usuarios();
create function public.lista_usuarios()
 returns table(user_id uuid, email text, nome text, telefone text, criado_em timestamp with time zone, ultimo_acesso timestamp with time zone, foto bigint, admin boolean, donos text[], fixo text[], freelancer boolean, funcionario text[], cliente boolean, passeios bigint, google boolean, email_inf text)
 language sql stable security definer set search_path to 'public', 'auth'
as $function$
  select u.id, u.email::text,
    coalesce(p.nome, c.nome, f.nome, (select m.nome from public.marinheiros m where m.user_id=u.id limit 1),
             nullif(u.raw_user_meta_data->>'full_name',''), nullif(u.raw_user_meta_data->>'name','')),
    coalesce(p.telefone, c.whatsapp, f.telefone, (select m.telefone from public.marinheiros m where m.user_id=u.id and m.telefone is not null limit 1)),
    u.created_at, u.last_sign_in_at,
    case when (u.raw_user_meta_data->>'foto') ~ '^[0-9]+$' then (u.raw_user_meta_data->>'foto')::bigint end,
    exists(select 1 from public.admins a where a.user_id=u.id),
    coalesce((select array_agg(d.lancha order by d.lancha) from public.donos d where d.user_id=u.id and not public.e_exemplo(d.lancha)), '{}'),
    coalesce((select array_agg(m.lancha order by m.lancha) from public.marinheiros m where m.user_id=u.id), '{}'),
    f.user_id is not null,
    coalesce((select array_agg(v.lancha order by v.lancha) from public.visualizadores v where v.user_id=u.id
               and not exists(select 1 from public.marinheiros m where m.user_id=u.id and m.lancha=v.lancha)), '{}'),
    c.user_id is not null,
    (select count(*) from public.anotacoes a where a.cliente_conta=u.id),
    coalesce(u.raw_app_meta_data->'providers' ? 'google', false),
    nullif(lower(btrim(coalesce(u.raw_user_meta_data->>'email_informado', ''))), '')
  from auth.users u
  left join public.perfis p on p.user_id=u.id
  left join public.clientes c on c.user_id=u.id
  left join public.freelancers f on f.user_id=u.id
  where public.painel_le()
  order by u.created_at desc;
$function$;
