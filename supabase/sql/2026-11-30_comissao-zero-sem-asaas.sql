-- publicar: auto
-- Rodrigo 30/11: parceiro/vendedor com comissão 0% não precisa de conta no Asaas (não tem nada a receber).
-- Sem aviso no app, sem janela, sem lembrete automático. Volta a pedir sozinho se a % passar de 0
-- ou se ele tiver comissão em R$ ainda a receber (ex.: venda direta com comissão escolhida por ele).
-- Idempotente (create or replace).

create or replace function public._vend_recebe(v public.vendedores)
returns boolean language sql stable security definer set search_path to 'public' as $$
  select coalesce(v.teto_pct, 1) > 0
      or exists (select 1 from public.pedidos px where px.vendedor = v.user_id and px.status in ('pendente', 'aprovado')
                  and px.comissao_paga is null and coalesce(px.preco_cliente, 0) > coalesce(px.preco_base, 0))
$$;
revoke all on function public._vend_recebe(public.vendedores) from public, anon, authenticated;

create or replace function public.vend_pede_asaas()
returns boolean language sql stable security definer set search_path to 'public' as $function$
  -- parceiro: sempre (Rodrigo 2026-11-11); vendedor: depois da primeira venda aprovada ou liberado à mão
  -- comissão 0% sem nada a receber: não pede (Rodrigo 2026-11-30)
  select coalesce((select (v.aviso_asaas or coalesce(v.parceiro,false) or exists(select 1 from pedidos p where p.vendedor_cod=v.codigo and p.status='aprovado'))
                          and public._vend_recebe(v)
                   from vendedores v where v.user_id=auth.uid() and v.ativo), false)
$function$;

create or replace function public.asaas_pendentes()
returns table(user_id uuid, primeiro_nome text, telefone text, etapa text, papel text)
language plpgsql stable security definer set search_path to 'public' as $function$
begin
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false) or auth.role() = 'service_role') then raise exception 'Sem acesso'; end if;
  return query
  with alvo as (
    select d.user_id, 'dono'::text papel from donos d where d.lancha <> 'miss-bardot' and d.lancha not in (select slug from lanchas where coalesce((dados->>'exemplo')::boolean,false))
    union
    select v.user_id, case when coalesce(v.parceiro,false) then 'parceiro' else 'vendedor' end from vendedores v where v.ativo and (v.aviso_asaas or coalesce(v.parceiro,false) or exists(select 1 from pedidos p where p.vendedor_cod=v.codigo and p.status='aprovado'))
      and public._vend_recebe(v) -- comissão 0% sem nada a receber: fora (Rodrigo 2026-11-30)
  ), um as (
    select a.user_id, min(a.papel) papel from alvo a where not exists(select 1 from admins ad where ad.user_id=a.user_id) group by a.user_id
  )
  select u.user_id,
    split_part(trim(coalesce(nullif(pf.nome,''), nullif(cl.nome,''), '')), ' ', 1),
    regexp_replace(coalesce(nullif(pf.telefone,''), cl.whatsapp, ''), '\D', '', 'g'),
    case when ac.user_id is null then 'conta' else 'documento' end,
    u.papel
  from um u
  left join asaas_contas ac on ac.user_id=u.user_id
  left join perfis pf on pf.user_id=u.user_id
  left join clientes cl on cl.user_id=u.user_id
  where ac.aprovada_em is null;
end $function$;

create or replace function public.asaas_lembrete_pendentes()
returns table(user_id uuid, nome text, telefone text, etapa text)
language sql stable security definer set search_path to 'public' as $function$
  with gente as (
    select d.user_id from public.donos d where d.lancha <> 'miss-bardot'
    union
    select v.user_id from public.vendedores v
     where coalesce(v.ativo, true) and (coalesce(v.aviso_asaas, false)
        or exists (select 1 from public.pedidos p where p.vendedor = v.user_id and p.status = 'aprovado'))
       and public._vend_recebe(v) -- comissão 0% sem nada a receber: fora (Rodrigo 2026-11-30)
  )
  select g.user_id,
         split_part(trim(coalesce(pf.nome, c.nome, '')), ' ', 1),
         regexp_replace(coalesce(nullif(c.whatsapp, ''), pf.telefone, ''), '\D', '', 'g'),
         case when a.user_id is null then 'conta' else 'documento' end
    from gente g
    left join public.perfis pf on pf.user_id = g.user_id
    left join public.clientes c on c.user_id = g.user_id
    left join public.asaas_contas a on a.user_id = g.user_id
   where (public.e_admin() or coalesce(public.papel_painel() = 'operador', false))
     and not exists (select 1 from public.admins x where x.user_id = g.user_id)
     and (a.user_id is null or (a.aprovada_em is null and a.criado_em >= '2026-11-11 16:35:00+00'))
$function$;

-- quem não precisa de conta Asaas agora: só vendedor/parceiro (não dono de lancha nem de jet ski) com 0% e nada a receber.
-- Usado pelos lembretes automáticos do documento/selfie (função asaas-docs) para não incomodar essa pessoa.
create or replace function public.asaas_dispensados(uids uuid[])
returns setof uuid language sql stable security definer set search_path to 'public' as $$
  select v.user_id from public.vendedores v
   where v.user_id = any(uids) and not public._vend_recebe(v)
     and not exists (select 1 from public.donos d where d.user_id = v.user_id and d.lancha <> 'miss-bardot')
     and not exists (select 1 from public.jetskis j where j.dono = v.user_id)
$$;
revoke all on function public.asaas_dispensados(uuid[]) from public, anon, authenticated;
grant execute on function public.asaas_dispensados(uuid[]) to service_role;
