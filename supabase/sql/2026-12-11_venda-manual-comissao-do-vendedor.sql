-- publicar: auto
-- Rodrigo 2026-12-11: em qualquer venda, se o cliente estiver ligado a um vendedor ou parceiro, esse vendedor ganha.
-- Quem vende já vê o preço com a comissão (como se fosse o valor normal) e a venda registra a divisão certa:
-- líquido do dono, parte do vendedor e parte da Búzios. Idempotente.
--
-- Antes: venda lançada à mão (painel do administrador, Lucas, consulta aprovada) só pegava o vendedor pelo vínculo da CONTA e,
-- sem passeio_preco_base, gravava preco_cliente = preco_base (comissão zero). Cliente que só veio pela "ref." do WhatsApp
-- (QR do parceiro, sem conta) não ficava ligado a ninguém.
--
-- 1) _vendedor_do_tel: de quem é o cliente pelo WhatsApp (conta ligada > lead confirmado do link/ref > ref do WhatsApp), 24 meses.
-- 2) _preco_vinculo: preço do cliente ligado, igual ao pedido do site (1º passeio do parceiro com desconto do QR: tabela - desconto,
--    comissão sai da parte da Búzios; depois e vendedor comum: base + % dele). _preco_vendedor passa a usar a mesma conta.
-- 3) preco_vinculo / precos_vinculo_dia: o painel do administrador pergunta o preço pelo WhatsApp do cliente ou pelo vendedor escolhido.
-- 4) registrar_ref_vendedor: a ref do WhatsApp também vira lead confirmado (vínculo de 24 meses, igual ao link com código).
-- 5) _ligar_passeio: venda manual de cliente ligado grava preco_cliente = valor da agenda e preco_base = valor - comissão
--    (comissão de vendas_manuais se houver; senão a do vendedor ligado, nunca entrando no líquido do dono).
-- 6) pedido_vendedor: respeita essa divisão (sessão app.venda_vendedor) em vez de recalcular.
-- 7) _consulta_ref_vendedor (Lucas): usa o mesmo vínculo (não só a ref de 90 dias) e o mesmo preço.

-- 1) vendedor do cliente pelo WhatsApp ---------------------------------------------------------------------------------------------
create or replace function public._vendedor_do_tel(p_tel text)
 returns uuid
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  with d as (select right(public._dig(p_tel), 10) t, length(public._dig(p_tel)) n)
  select x.vendedor from (
    select cv.vendedor, 1 ordem, cv.ate em from public.clientes cl join public.cliente_vendedor cv on cv.cliente = cl.user_id, d
     where d.n >= 10 and right(public._dig(cl.whatsapp), 10) = d.t and cv.ate > now()
    union all
    select l.vendedor, 2, l.criado_em from public.vendedor_leads l, d
     where d.n >= 10 and right(l.telefone, 10) = d.t and l.concluido_em is null
       and l.criado_em > now() - interval '24 months' and (l.origem <> 'link' or l.wa_ok_em is not null)
    union all
    select r.vendedor, 3, r.criado_em from public.ref_vendedor_tel r, d
     where d.n >= 10 and r.tel = d.t and r.criado_em > now() - interval '24 months'
  ) x join public.vendedores v on v.user_id = x.vendedor and v.ativo
  order by x.ordem, x.em desc limit 1;
$function$;
revoke all on function public._vendedor_do_tel(text) from public, anon, authenticated;
grant execute on function public._vendedor_do_tel(text) to service_role;

-- é o 1º passeio desse cliente (pelo WhatsApp) com esse vendedor?
create or replace function public._primeiro_com(vu uuid, p_tel text)
 returns boolean
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select not exists (
    select 1 from public.pedidos p join public.clientes cl on cl.user_id = p.cliente
     where p.vendedor = vu and p.status in ('pendente', 'aprovado')
       and length(public._dig(p_tel)) >= 10 and right(public._dig(cl.whatsapp), 10) = right(public._dig(p_tel), 10));
$function$;
revoke all on function public._primeiro_com(uuid, text) from public, anon, authenticated;
grant execute on function public._primeiro_com(uuid, text) to service_role;

-- 2) preço do cliente ligado (mesma conta do pedido_vendedor) --------------------------------------------------------------------
create or replace function public._preco_vinculo(vu uuid, primeiro boolean, l text, d date, h text)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
declare v public.vendedores%rowtype; tab numeric; base numeric; pct numeric; preco numeric; com numeric; dp numeric := 0;
        parc boolean; prim boolean := false;
begin
  select * into v from public.vendedores where user_id = vu and ativo;
  if v.user_id is null then return null; end if;
  tab := public.preco_tabela(l, d, h);
  if tab is null or tab <= 0 then return null; end if;
  parc := coalesce(v.parceiro, false);
  if exists (select 1 from public.donos o where o.user_id = v.user_id and o.lancha = l) then
    preco := tab; base := tab; com := 0;  -- lancha do próprio vendedor: sem comissão
  elsif parc and coalesce(primeiro, true) then
    -- 1º passeio pelo QR do parceiro (Rodrigo 2026-12-11): cliente paga tabela - desconto; a comissão sai da parte da Búzios
    prim := true;
    com := round(tab * least(greatest(coalesce(v.teto_pct, 5), 0), 10) / 100);
    dp := public._parc_bz_total(l, d, h, tab, v.desc_pct, v.desc_valor, com);
    base := tab - dp; preco := base + com; dp := greatest(tab - preco, 0);  -- desconto = quanto o cliente paga abaixo da tabela
  else
    -- vendedor comum, ou parceiro do 2º passeio em diante: base (com bz_pct do vendedor comum) + % dele, igual ao pedido do site
    base := tab - case when parc then 0 else public._bz_reducao(l, d, h, v.bz_pct) end;
    pct := least(greatest(coalesce(v.teto_pct, case when parc then 5 else 1 end), 0), 10);  -- vazio: 5% parceiro / 1% vendedor (igual ao pedido_vendedor)
    preco := round(base * (1 + pct / 100)); com := preco - base;
  end if;
  return jsonb_build_object('codigo', v.codigo, 'parceiro', parc, 'primeiro', prim, 'tabela', tab, 'base', base, 'preco', preco,
                            'comissao', com, 'desconto', dp);
end $function$;
revoke all on function public._preco_vinculo(uuid, boolean, text, date, text) from public, anon, authenticated;
grant execute on function public._preco_vinculo(uuid, boolean, text, date, text) to service_role;

-- a cotação do Lucas com ref (preco_vendedor) continua igual: cliente novo do link = 1º passeio
create or replace function public._preco_vendedor(uid uuid, l text, d date, h text)
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select public._preco_vinculo(uid, true, l, d, h);
$function$;
revoke all on function public._preco_vendedor(uuid, text, date, text) from public, anon, authenticated;
grant execute on function public._preco_vendedor(uuid, text, date, text) to service_role;

-- 3) preço para o painel do administrador -----------------------------------------------------------------------------------------
-- pelo WhatsApp do cliente (vínculo manda) ou, sem vínculo, pelo vendedor escolhido
create or replace function public.preco_vinculo(p_tel text, p_cod text, l text, d date, h text)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
declare vu uuid; tel boolean := false; r jsonb; nm text;
begin
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false)) then raise exception 'Sem acesso'; end if;
  if length(public._dig(p_tel)) >= 10 then vu := public._vendedor_do_tel(p_tel); tel := vu is not null; end if;
  if vu is null and nullif(btrim(coalesce(p_cod, '')), '') is not null then
    select user_id into vu from public.vendedores where user_id = public._vendedor_por_codigo(p_cod) and ativo;
  end if;
  if vu is null then return null; end if;
  r := public._preco_vinculo(vu, public._primeiro_com(vu, p_tel), l, d, h);
  if r is null then
    r := (select jsonb_build_object('codigo', v.codigo, 'parceiro', coalesce(v.parceiro, false)) from public.vendedores v where v.user_id = vu);
  end if;
  select coalesce(nullif(btrim(v.empresa), ''), nullif(btrim(p.nome), ''), nullif(btrim(c.nome), ''), v.codigo) into nm
    from public.vendedores v left join public.perfis p on p.user_id = v.user_id left join public.clientes c on c.user_id = v.user_id
   where v.user_id = vu;
  return r || jsonb_build_object('nome', nm, 'pelo_whatsapp', tel);
end $function$;
revoke all on function public.preco_vinculo(text, text, text, date, text) from public, anon;
grant execute on function public.preco_vinculo(text, text, text, date, text) to authenticated, service_role;

-- Lanchas livres com "Cliente de qual vendedor?": preço de 4h e 7h de cada lancha para um cliente novo desse vendedor
create or replace function public.precos_vinculo_dia(p_cod text, d date)
 returns table(lancha text, preco4 numeric, preco7 numeric, comissao4 numeric, comissao7 numeric, primeiro boolean)
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
declare vu uuid; x record; a jsonb; b jsonb;
begin
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false)) then raise exception 'Sem acesso'; end if;
  select user_id into vu from public.vendedores where user_id = public._vendedor_por_codigo(p_cod) and ativo;
  if vu is null or d is null then return; end if;
  for x in select p.lancha from public.precos p loop
    a := public._preco_vinculo(vu, true, x.lancha, d, 'manha');
    b := public._preco_vinculo(vu, true, x.lancha, d, 'dia');
    if a is null and b is null then continue; end if;
    lancha := x.lancha; preco4 := (a->>'preco')::numeric; preco7 := (b->>'preco')::numeric;
    comissao4 := (a->>'comissao')::numeric; comissao7 := (b->>'comissao')::numeric;
    primeiro := coalesce((a->>'primeiro')::boolean, (b->>'primeiro')::boolean, false);
    return next;
  end loop;
end $function$;
revoke all on function public.precos_vinculo_dia(text, date) from public, anon;
grant execute on function public.precos_vinculo_dia(text, date) to authenticated, service_role;

-- 4) a ref do WhatsApp liga o cliente ao vendedor (lead confirmado, 24 meses; o lead de quem trouxe primeiro continua valendo) --------------
create or replace function public.registrar_ref_vendedor(p_tel text, p_cod text)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare v public.vendedores%rowtype; dig text := right(regexp_replace(coalesce(p_tel, ''), '\D', '', 'g'), 10);
        f text := regexp_replace(coalesce(p_tel, ''), '\D', '', 'g'); cc text;
begin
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
                      where length(public._dig(x.t)) >= 10 and right(public._dig(x.t), 10) = dig and public.e_equipe(x.user_id)) then
    cc := case when left(f, 2) = '55' then '55' else coalesce((select c from unnest(array['34','51','52','53','54','56','57','58','502','503','504','505','506','507','591','593','595','598']) c where left(f, length(c)) = c limit 1), '') end;
    begin
      insert into public.vendedor_leads (vendedor, nome, telefone, lang, origem, wa_ok_em)
        values (v.user_id, 'Cliente do WhatsApp', f, case when cc = '55' then 'pt' when cc <> '' then 'es' else 'en' end, 'ref', now())
        on conflict (telefone) do update set wa_ok_em = coalesce(vendedor_leads.wa_ok_em, now())
          where vendedor_leads.vendedor = excluded.vendedor and vendedor_leads.concluido_em is null;
    exception when others then null;  -- nunca impede o registro da ref
    end;
  end if;
  return jsonb_build_object('ok', true, 'codigo', v.codigo, 'parceiro', coalesce(v.parceiro, false));
end $function$;
revoke all on function public.registrar_ref_vendedor(text, text) from public, anon;
grant execute on function public.registrar_ref_vendedor(text, text) to authenticated, service_role;

-- 5) e 6) venda manual: divisão calculada no servidor ----------------------------------------------------------------------------
do $$
declare s text; n text;
begin
  s := pg_get_functiondef('public._ligar_passeio(bigint, uuid)'::regprocedure);
  if position('app.venda_vendedor' in s) = 0 then
    n := s;
    n := replace(n, 'princ bigint; nl int; m record; bc timestamptz; cup bigint;',
                    'princ bigint; nl int; m record; bc timestamptz; cup bigint; vu uuid; vc numeric; vcod text; hh text; pv jsonb; nt numeric; hs numeric; vtab numeric;');
    n := replace(n,
'  if not exists (select 1 from public.pedidos where bloqueio_id = bid) then
    if n.origem = ''buzios'' and n.valor > 0 and coalesce(n.sinal, 0) = 0 then',
'  if not exists (select 1 from public.pedidos where bloqueio_id = bid) then
    -- (Rodrigo 2026-12-11) cliente ligado a um vendedor/parceiro: a venda lançada à mão também é dele. O valor da agenda é o que o
    -- cliente paga; a comissão é a da venda do vendedor (vendas_manuais) ou a do vínculo, nunca entrando no líquido do dono.
    vcod := null; vtab := null;
    -- venda de vendedor já paga por fora (vendas_manuais.paga): fica como antes, para não pagar a comissão duas vezes
    if pb is null and n.origem = ''buzios'' and n.valor > 0 and not public.e_equipe(uid)
       and not exists (select 1 from public.vendas_manuais x where x.bloqueio_id = bid and x.paga is not null) then
      begin
        select vm.vendedor, vm.comissao into vu, vc from public.vendas_manuais vm
          join public.vendedores v on v.user_id = vm.vendedor and v.ativo where vm.bloqueio_id = bid;
        if vu is null then
          select cv.vendedor into vu from public.cliente_vendedor cv join public.vendedores v on v.user_id = cv.vendedor and v.ativo
           where cv.cliente = uid and cv.ate > now();
          if vu is null then vu := public._vendedor_do_tel(n.telefone); end if;
          if vu is not null and vu <> uid then
            hh := b.horario;
            if hh in (''manha'', ''tarde'') and n.hora_ini ~ ''^\d{1,2}:\d{2}'' and n.hora_fim ~ ''^\d{1,2}:\d{2}'' then
              hs := extract(epoch from (n.hora_fim::time - n.hora_ini::time)) / 3600;
              if hs > 0 and hs <= 3 and public.preco_tabela(b.lancha, b.data, ''3h'') > 0 then hh := ''3h''; end if;
            end if;
            pv := public._preco_vinculo(vu, not exists (select 1 from public.pedidos p where p.cliente = uid and p.vendedor = vu
                                                          and p.status in (''pendente'', ''aprovado'')), b.lancha, b.data, hh);
            vc := (pv->>''comissao'')::numeric;
            nt := case when b.lancha <> ''miss-bardot'' then public.preco_neto_tabela(b.lancha, b.data, hh) end;
            if vc > 0 and nt > 0 then vc := least(vc, greatest(n.valor - nt, 0)); end if;
            vtab := (pv->>''tabela'')::numeric;  -- tabela do período usado (3h quando o passeio é curto), para o desconto do pedido
          end if;
        end if;
        if vu = uid then vu := null; end if;
        if vu is not null then
          select codigo into vcod from public.vendedores where user_id = vu;
          vc := round(least(greatest(coalesce(vc, 0), 0), n.valor - 1), 2);
          if vcod is not null then pb := n.valor - vc; end if;
        end if;
      exception when others then vcod := null; pb := null;
      end;
    end if;
    perform set_config(''app.venda_vendedor'', coalesce(vcod, ''''), true);
    perform set_config(''app.venda_tab'', coalesce(vtab::text, ''''), true);
    if n.origem = ''buzios'' and n.valor > 0 and coalesce(n.sinal, 0) = 0 then');
    n := replace(n,
'  -- as outras lanchas do grupo entram na mesma conta',
'  perform set_config(''app.venda_vendedor'', '''', true);
  perform set_config(''app.venda_tab'', '''', true);
  -- as outras lanchas do grupo entram na mesma conta');
    if position('app.venda_vendedor'', coalesce(vcod' in n) = 0 or position('vu uuid; vc numeric' in n) = 0
       or position('perform set_config(''app.venda_vendedor'', '''', true);' in n) = 0 then
      raise exception '_ligar_passeio: trecho esperado não encontrado, nada foi alterado';
    end if;
    execute n;
  end if;

  s := pg_get_functiondef('public.pedido_vendedor()'::regprocedure);
  if position('app.venda_vendedor' in s) = 0 then
    n := s;
    n := replace(n, 'dp numeric; oc numeric; tb numeric; rd numeric;', 'dp numeric; oc numeric; tb numeric; rd numeric; mv text;');
    n := replace(n,
'    if r.vendedor is not null and r.ate > now() then
      select * into v from vendedores where user_id = r.vendedor and ativo;
    end if;',
'    -- (2026-12-11) venda lançada à mão para cliente ligado (_ligar_passeio): vendedor e divisão já vêm do servidor
    mv := nullif(current_setting(''app.venda_vendedor'', true), '''');
    if mv is not null then
      select * into v from vendedores where user_id = public._vendedor_por_codigo(mv) and ativo;
    end if;
    if v.user_id is null and r.vendedor is not null and r.ate > now() then
      select * into v from vendedores where user_id = r.vendedor and ativo;
    end if;');
    n := replace(n,
'    if v.user_id is null then
      new.vendedor_cod := null; new.acrescimo_pct := null; new.preco_cliente := null;',
'    if v.user_id is null then
      if mv is not null and new.preco_cliente > 0 then new.preco_base := new.preco_cliente; end if; -- sem vendedor: o cliente paga o valor da agenda
      new.vendedor_cod := null; new.acrescimo_pct := null; new.preco_cliente := null;');
    n := replace(n,
'      -- comissão da Búzios reduzida para este vendedor (Rodrigo 2026-11-10): a base do pedido cai, o banco calcula
',
'      if mv is not null and new.preco_base > 0 and new.preco_cliente >= new.preco_base then
        -- (2026-12-11) venda manual: preco_cliente = valor da agenda, preco_base = valor - comissão (calculados no _ligar_passeio).
        -- 1º passeio do parceiro: desc_parceiro = tudo que sai da parte da Búzios (preco_base + desc_parceiro = tabela, como no site)
        tb := coalesce(nullif(current_setting(''app.venda_tab'', true), '''')::numeric, public.preco_tabela(new.lancha, new.data, new.horario));
        new.desc_parceiro := case when coalesce(v.parceiro, false) and tb > new.preco_base
          and not exists (select 1 from pedidos p where p.cliente = new.cliente and p.vendedor = v.user_id and p.status in (''pendente'', ''aprovado''))
          then tb - new.preco_base end;
        new.acrescimo_pct := round((new.preco_cliente / new.preco_base - 1) * 100, 1);
      else
      -- comissão da Búzios reduzida para este vendedor (Rodrigo 2026-11-10): a base do pedido cai, o banco calcula
');
    n := replace(n,
'      end if;
      insert into cliente_vendedor (cliente, vendedor, ate)',
'      end if;
      end if;
      insert into cliente_vendedor (cliente, vendedor, ate)');
    if position('mv := nullif(current_setting' in n) = 0 or position('venda manual: preco_cliente' in n) = 0
       or position('end if;
      end if;
      insert into cliente_vendedor' in n) = 0 or position('then new.preco_base := new.preco_cliente; end if;' in n) = 0
       or position('rd numeric; mv text;' in n) = 0 then
      raise exception 'pedido_vendedor: trecho esperado não encontrado, nada foi alterado';
    end if;
    execute n;
  end if;

  -- 7) Lucas: mesma regra de vínculo e preço
  s := pg_get_functiondef('public._consulta_ref_vendedor()'::regprocedure);
  if position('_vendedor_do_tel' in s) = 0 then
    n := s;
    n := replace(n, '  select r.vendedor into rv from public.ref_vendedor_tel r where r.tel = dig and r.criado_em > now() - interval ''90 days'';',
                    '  rv := public._vendedor_do_tel(new.telefone);  -- (2026-12-11) conta ligada, lead do link/ref ou ref do WhatsApp, 24 meses');
    n := replace(n, '  pv := public._preco_vendedor(rv, new.lancha, new.data, hh);',
                    '  pv := public._preco_vinculo(rv, public._primeiro_com(rv, new.telefone), new.lancha, new.data, hh);');
    n := replace(n, '    nt := public.preco_neto_tabela(new.lancha, new.data, hh);',
                    '    nt := case when new.lancha <> ''miss-bardot'' then public.preco_neto_tabela(new.lancha, new.data, hh) end;  -- Miss Bardot: tudo é da Búzios');
    if position('_vendedor_do_tel' in n) = 0 or position('_preco_vinculo' in n) = 0 or position('miss-bardot' in n) = 0 then
      raise exception '_consulta_ref_vendedor: trecho esperado não encontrado, nada foi alterado';
    end if;
    execute n;
  end if;
end $$;

-- permissões de volta (CLAUDE.md: função recriada devolve o service_role)
grant execute on function public._ligar_passeio(bigint, uuid) to service_role;
