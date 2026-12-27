-- publicar: auto
-- Rodrigo 2026-12-27: "o vendedor tá trazendo o cliente e o cliente acaba não ficando linkado a ele... revisa pra ver se tá linkando 100%".
-- Idempotente (só create or replace; as permissões das funções que já existem ficam como estão).
--
-- Buraco 1 (o 9 do celular): o WhatsApp manda muitos celulares do Brasil SEM o 9 (55 22 8xxx-xxxx, 12 dígitos), mas a conta do
-- cliente, o convite e o painel gravam COM o 9 (55 22 9 8xxx-xxxx). A busca do vendedor comparava os 10 últimos dígitos (ou o
-- número inteiro), então o mesmo cliente com e sem o 9 virava duas pessoas. Conferido em 27/12: 3 das 4 refs reais gravadas sem
-- o 9 (KASSIO132, PETRUSSIA76, DANIEL450) NÃO seriam achadas se o número viesse digitado com o 9 (conta, painel, convite).
-- Agora todas as buscas usam _tel_igual: mesmos 10 últimos dígitos OU mesma chave do Brasil (_tel_chave: sem 55 e sem o 9).
-- Simulado nos dados reais (704 números): nenhum cliente que já tinha vendedor mudou de vendedor; só passaram a ser achados
-- os mesmos números escritos com/sem o 9 e com/sem o 55.
--
-- Buraco 2 (cliente que já tinha conta): a ref do WhatsApp "(ref. CODIGO)" só virava lead. Quem já tinha conta (WhatsApp
-- confirmado) e ainda não tinha vendedor continuava sem vendedor na conta, e um pedido feito pelo site saía sem o vendedor.
-- Agora registrar_ref_vendedor também liga essa conta na hora (24 meses), com as mesmas regras de sempre: nunca equipe, nunca
-- o próprio vendedor, nunca quem o administrador desligou desse vendedor, e não troca um vendedor que ainda vale.

-- 0) mesmo telefone? -------------------------------------------------------------------------------------------------------------
create or replace function public._tel_igual(a text, b text)
 returns boolean
 language sql
 immutable
 set search_path to 'public'
as $function$
  select coalesce(length(public._dig(a)) >= 10 and length(public._dig(b)) >= 10
    and (right(public._dig(a), 10) = right(public._dig(b), 10) or public._tel_chave(a) = public._tel_chave(b)), false)
$function$;
revoke all on function public._tel_igual(text, text) from public, anon, authenticated;
grant execute on function public._tel_igual(text, text) to service_role;

-- 1) vendedor do cliente pelo WhatsApp (conta ligada > lead confirmado do link/ref > ref do WhatsApp), 24 meses ---------------------
create or replace function public._vendedor_do_tel(p_tel text)
 returns uuid
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select x.vendedor from (
    select cv.vendedor, 1 ordem, cv.ate em from public.clientes cl join public.cliente_vendedor cv on cv.cliente = cl.user_id
     where public._tel_igual(cl.whatsapp, p_tel) and cv.ate > now()
    union all
    select l.vendedor, 2, l.criado_em from public.vendedor_leads l
     where public._tel_igual(l.telefone, p_tel) and l.concluido_em is null
       and l.criado_em > now() - interval '24 months' and (l.origem <> 'link' or l.wa_ok_em is not null)
    union all
    select r.vendedor, 3, r.criado_em from public.ref_vendedor_tel r
     where public._tel_igual(r.tel, p_tel) and r.criado_em > now() - interval '24 months'
  ) x join public.vendedores v on v.user_id = x.vendedor and v.ativo
  order by x.ordem, x.em desc limit 1;
$function$;

-- 2) o painel pergunta de quem é o cliente pelo WhatsApp ---------------------------------------------------------------------------
create or replace function public.vendedor_do_cliente(tel text)
 returns table(codigo text, nome text, empresa text, parceiro boolean, pct numeric, primeiro boolean)
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  with x as (
    select cv.vendedor, cl.user_id cliente, 1 ordem from clientes cl join cliente_vendedor cv on cv.cliente = cl.user_id
      where public._tel_igual(cl.whatsapp, tel) and cv.ate > now()
    union all
    select l.vendedor, null::uuid, 2 from vendedor_leads l
      where public._tel_igual(l.telefone, tel) and l.concluido_em is null
        and l.criado_em > now() - interval '24 months' and (l.origem <> 'link' or l.wa_ok_em is not null))
  select v.codigo,
    coalesce(p.nome, c.nome, f.nome, (select m.nome from marinheiros m where m.user_id = v.user_id limit 1), v.codigo),
    nullif(btrim(v.empresa), ''), coalesce(v.parceiro, false),
    coalesce(v.teto_pct, (v.pcts->>'alta')::numeric, 3),
    coalesce(v.parceiro, false) and not exists (select 1 from pedidos pd where pd.cliente = x.cliente and pd.vendedor = v.user_id and pd.status in ('pendente', 'aprovado'))
  from x join vendedores v on v.user_id = x.vendedor and v.ativo
    left join perfis p on p.user_id = v.user_id left join clientes c on c.user_id = v.user_id left join freelancers f on f.user_id = v.user_id
  where public.painel_le()
  order by x.ordem limit 1;
$function$;

-- 3) 1º passeio com o parceiro? ----------------------------------------------------------------------------------------------------
create or replace function public._primeiro_com(vu uuid, p_tel text)
 returns boolean
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select not exists (
    select 1 from public.pedidos p join public.clientes cl on cl.user_id = p.cliente
     where p.vendedor = vu and p.status in ('pendente', 'aprovado') and public._tel_igual(cl.whatsapp, p_tel));
$function$;

-- 4) conta nova ou WhatsApp confirmado: liga ao vendedor do lead (link, ref do WhatsApp ou passeio) -----------------------------------
create or replace function public.liga_lead_vendedor()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public', 'auth'
as $function$
declare l vendedor_leads%rowtype; em text; r cliente_vendedor%rowtype; tel text;
begin
  if public.e_equipe(new.user_id) then return new; end if;
  select * into r from cliente_vendedor where cliente = new.user_id;
  if r.vendedor is not null and r.ate > now() then return new; end if; -- já ligado
  select lower(email) into em from auth.users where id = new.user_id and email_confirmed_at is not null;
  tel := case when new.whatsapp_ok_em is not null then nullif(regexp_replace(coalesce(new.whatsapp,''), '\D', '', 'g'), '') end;
  if tel is null and em is null then return new; end if;
  select x.* into l from vendedor_leads x join vendedores v on v.user_id = x.vendedor and v.ativo
    where x.criado_em > now() - interval '24 months' and x.vendedor <> new.user_id and x.vendedor is distinct from r.desvinculado_de
      and ((tel is not null and public._tel_igual(x.telefone, tel)) or (em is not null and x.email = em))
    order by x.criado_em limit 1;
  if l.id is null then return new; end if;
  insert into cliente_vendedor (cliente, vendedor, ate) values (new.user_id, l.vendedor, now() + interval '24 months')
    on conflict (cliente) do update set vendedor = excluded.vendedor, ate = excluded.ate;
  update vendedor_leads set concluido_em = now() where id = l.id and concluido_em is null;
  return new;
end $function$;

-- 5) cliente do passeio do dono criou a conta pelo convite ----------------------------------------------------------------------------
create or replace function public.tg_anotacao_lead()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare lv vendedor_leads%rowtype; r cliente_vendedor%rowtype;
begin
  if new.origem is distinct from 'fora' then return null; end if;
  -- passeio novo (ou WhatsApp corrigido) de um cliente sem conta: guarda que veio pelo dono
  if tg_op = 'INSERT' or new.telefone is distinct from old.telefone then
    perform public.lead_do_passeio(new.bloqueio_id, auth.uid());
  end if;
  -- o cliente criou a conta pelo convite desse passeio: liga ao dono na hora (mesmo sem confirmar o WhatsApp)
  if new.cliente_conta is not null and (tg_op = 'INSERT' or old.cliente_conta is distinct from new.cliente_conta)
     and not public.e_equipe(new.cliente_conta) then
    select * into lv from vendedor_leads x where x.origem = 'passeio' and x.concluido_em is null
      and public._tel_igual(x.telefone, new.telefone) and x.criado_em > now() - interval '24 months'
      and exists (select 1 from vendedores v where v.user_id = x.vendedor and v.ativo) and x.vendedor <> new.cliente_conta
    order by x.criado_em limit 1;
    if lv.id is not null then
      select * into r from cliente_vendedor where cliente = new.cliente_conta;
      if (r.vendedor is null or r.ate is null or r.ate <= now()) and lv.vendedor is distinct from r.desvinculado_de then
        insert into cliente_vendedor (cliente, vendedor, ate) values (new.cliente_conta, lv.vendedor, now() + interval '24 months')
          on conflict (cliente) do update set vendedor = excluded.vendedor, ate = excluded.ate;
        update vendedor_leads set concluido_em = now() where id = lv.id;
      end if;
    end if;
  end if;
  return null;
end $function$;

-- 6) mensagem com "(ref. CODIGO)" no WhatsApp oficial (ponte da VPS, como operador) ------------------------------------------------
create or replace function public.registrar_ref_vendedor(p_tel text, p_cod text)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare v public.vendedores%rowtype; dig text := right(regexp_replace(coalesce(p_tel, ''), '\D', '', 'g'), 10);
        f text := regexp_replace(coalesce(p_tel, ''), '\D', '', 'g'); cc text; cu uuid; r public.cliente_vendedor%rowtype;
begin
  -- o operador (ponte da VPS) PRECISA continuar aqui: sem ele nenhuma ref é gravada (caso 12-24/12/2026)
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false) or coalesce(auth.role(), '') = 'service_role') then
    raise exception 'Sem acesso'; end if;
  if length(dig) < 8 then return jsonb_build_object('ok', false); end if;
  select * into v from public.vendedores where user_id = public._vendedor_por_codigo(p_cod) and ativo;
  if v.user_id is null then return jsonb_build_object('ok', false); end if;
  insert into public.ref_vendedor_tel (tel, vendedor) values (dig, v.user_id)
    on conflict (tel) do update set vendedor = excluded.vendedor, criado_em = now();
  -- (2026-12-11) a mensagem veio do próprio WhatsApp do cliente: vale como lead confirmado (como o código do link)
  if (length(f) = 10 or length(f) = 11) and left(f, 2) <> '55' then f := '55' || f; end if;
  if length(f) between 12 and 16
     and not exists (select 1 from (select user_id, whatsapp t from public.clientes union all select user_id, telefone from public.perfis
                                    union all select user_id, telefone from public.marinheiros union all select user_id, telefone from public.freelancers) x
                      where public._tel_igual(x.t, f) and public.e_equipe(x.user_id)) then
    cc := case when left(f, 2) = '55' then '55' else coalesce((select c from unnest(array['34','51','52','53','54','56','57','58','502','503','504','505','506','507','591','593','595','598']) c where left(f, length(c)) = c limit 1), '') end;
    begin
      insert into public.vendedor_leads (vendedor, nome, telefone, lang, origem, wa_ok_em)
        values (v.user_id, 'Cliente do WhatsApp', f, case when cc = '55' then 'pt' when cc <> '' then 'es' else 'en' end, 'ref', now())
        on conflict (telefone) do update set wa_ok_em = coalesce(vendedor_leads.wa_ok_em, now())
          where vendedor_leads.vendedor = excluded.vendedor and vendedor_leads.concluido_em is null;
    exception when others then null;  -- nunca impede o registro da ref
    end;
    -- (2026-12-27) cliente que JÁ tem conta com esse WhatsApp confirmado e está sem vendedor: liga a conta agora (24 meses)
    begin
      select cl.user_id into cu from public.clientes cl
       where cl.whatsapp_ok_em is not null and public._tel_igual(cl.whatsapp, f) and cl.user_id <> v.user_id
         and not public.e_equipe(cl.user_id)
       order by cl.criado_em limit 1;
      if cu is not null then
        select * into r from public.cliente_vendedor where cliente = cu;
        if (r.vendedor is null or r.ate is null or r.ate <= now()) and v.user_id is distinct from r.desvinculado_de then
          insert into public.cliente_vendedor (cliente, vendedor, ate) values (cu, v.user_id, now() + interval '24 months')
            on conflict (cliente) do update set vendedor = excluded.vendedor, ate = excluded.ate;
          update public.vendedor_leads set concluido_em = now()
           where vendedor = v.user_id and origem = 'ref' and concluido_em is null and public._tel_igual(telefone, f);
        end if;
      end if;
    exception when others then null;  -- nunca impede o registro da ref
    end;
  end if;
  return jsonb_build_object('ok', true, 'codigo', v.codigo, 'parceiro', coalesce(v.parceiro, false));
end $function$;
