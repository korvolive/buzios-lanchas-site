-- publicar: auto
-- Vendedor escolhe 4h, 5h ou 6h dentro da janela livre (Rodrigo 24/12: "faz e já revisa para não ter erro nenhum").
-- Ex.: Miss Bardot 26/12 alugada 9h-13h: o vendedor vende 13h-17h, 13h-18h ou 13h-19h, com a hora extra da regra de 18/12
-- (hora a mais = valor do turno / 4; na Miss Bardot 20% mais barata). O valor é calculado AQUI no servidor, nunca vem da tela.
--
-- O que muda:
-- 1) _preco_horas_cliente: valor do passeio com horas a mais a partir do valor de 4h (arredondado de R$ 10 em R$ 10).
-- 2) oferta_vendedor_horas: igual à oferta_vendedor, com hora de entrada e saída. Só manhã/tarde, 5h ou 6h inteiras,
--    entre 9h e 19h (Réveillon e noite ficam fora), sem cruzar outra reserva nem manutenção. Grava na oferta o horário e o
--    valor-base (tabela, menos a redução da Búzios deste vendedor quando houver) já com as horas a mais.
--    A oferta_vendedor antiga (4h) continua igual.
-- 3) pedido_vendedor: a redução da Búzios do vendedor (bz_pct) não reescreve o valor de uma oferta COM VALOR feita pelo
--    próprio vendedor (a redução já foi aplicada na oferta). Ofertas antigas de vendedor não têm valor: nada muda para elas.
-- 4) tg_repasse_auto e pedido_cupom_teto: usam o líquido do dono com a hora extra (_neto_hora_extra) quando o pedido tem
--    horas a mais e a agenda ainda não tem o líquido. Sem hora extra, _neto_hora_extra devolve null e tudo fica como antes.
-- create or replace mantém as permissões das funções que já existem.

create or replace function public._preco_horas_cliente(l text, h text, hi text, hf text, base numeric)
returns numeric language plpgsql immutable set search_path to 'public' as $$
declare hs numeric; f numeric;
begin
  if base is null or base <= 0 or h not in ('manha', 'tarde') or hi is null or hf is null
     or public._hm_min(hi) is null or public._hm_min(hf) is null then return base; end if;
  hs := (public._hm_min(hf) - public._hm_min(hi)) / 60.0;
  if hs <= 4 then return base; end if;
  f := case when l = 'miss-bardot' then 0.8 else 1 end; -- Miss Bardot: hora extra 20% mais barata (Rodrigo 18/12)
  return round(base * (4 + (hs - 4) * f) / 4 / 10) * 10;
end $$;
revoke all on function public._preco_horas_cliente(text, text, text, text, numeric) from public, anon, authenticated;
grant execute on function public._preco_horas_cliente(text, text, text, text, numeric) to service_role;

create or replace function public.oferta_vendedor_horas(lancha text, data date, horario text, pessoas integer, comissao numeric, hora_ini text, hora_fim text)
returns uuid language plpgsql security definer set search_path to 'public' as $$
declare v public.vendedores%rowtype; novo uuid; tab numeric; base numeric; val numeric; teto numeric; a int; b int; hoje date;
begin
  select * into v from public.vendedores where user_id = auth.uid() and ativo;
  if v.user_id is null then raise exception 'vendedor'; end if;
  if not public._vendedor_vende_lancha(v.user_id, oferta_vendedor_horas.lancha) then raise exception 'cidade'; end if;
  hoje := (now() at time zone 'America/Sao_Paulo')::date;
  if data is null or data < hoje then raise exception 'data'; end if;
  if horario not in ('manha', 'tarde') then raise exception 'horario'; end if;
  if hora_ini !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' or hora_fim !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' then raise exception 'horas'; end if;
  a := public._hm_min(hora_ini); b := public._hm_min(hora_fim);
  -- 5h ou 6h inteiras, entre 9h e 19h
  if a is null or b is null or a < 540 or b > 1140 or (b - a) not in (300, 360) then raise exception 'horas'; end if;
  -- manhã começa antes das 13h; tarde começa a partir das 12h (igual às travas do painel)
  if (horario = 'manha' and a >= 780) or (horario = 'tarde' and a < 720) then raise exception 'horas'; end if;
  if not public._hora_extra_janela_ok(data, horario, hora_ini, hora_fim) then raise exception 'horas'; end if;
  -- venda do dia: fecha 1h antes de começar
  if data = hoje and a < extract(hour from now() at time zone 'America/Sao_Paulo')::int * 60
                       + extract(minute from now() at time zone 'America/Sao_Paulo')::int + 60 then raise exception 'ocupada'; end if;
  if exists (select 1 from public.manutencoes m where m.lancha = oferta_vendedor_horas.lancha and m.de <= data and data <= m.ate) then raise exception 'ocupada'; end if;
  if public._choca_janela(oferta_vendedor_horas.lancha, data, horario, hora_ini, hora_fim, null) then raise exception 'ocupada'; end if;
  tab := public.preco_tabela(oferta_vendedor_horas.lancha, data, horario);
  if not (tab > 0) then raise exception 'valor'; end if;
  base := tab;
  -- mesma redução da Búzios que o pedido_vendedor aplicaria (não vale para parceiro, Miss Bardot nem lancha do próprio vendedor)
  if not coalesce(v.parceiro, false) and coalesce(v.bz_pct, 100) < 100
     and not exists (select 1 from public.donos d where d.user_id = v.user_id and d.lancha = oferta_vendedor_horas.lancha) then
    base := tab - coalesce(public._bz_reducao(oferta_vendedor_horas.lancha, data, horario, v.bz_pct), 0);
  end if;
  val := public._preco_horas_cliente(oferta_vendedor_horas.lancha, horario, hora_ini, hora_fim, base);
  if not (val > base) then raise exception 'valor'; end if;
  teto := public._teto_comissao_manual(val);
  if comissao is null or comissao < 0 or comissao > teto then raise exception 'comissao'; end if;
  if (select count(*) from public.ofertas o where o.vendedor = v.user_id and o.criado_em > now() - interval '1 day') >= 200 then raise exception 'muitos'; end if;
  insert into public.ofertas (lancha, data, horario, hora_ini, hora_fim, pessoas, valor, criado_por, vendedor, comissao)
    values (oferta_vendedor_horas.lancha, data, horario, hora_ini, hora_fim, nullif(pessoas, 0), val, v.user_id, v.user_id, round(comissao))
    returning id into novo;
  return novo;
end $$;
revoke all on function public.oferta_vendedor_horas(text, date, text, integer, numeric, text, text) from public, anon;
grant execute on function public.oferta_vendedor_horas(text, date, text, integer, numeric, text, text) to authenticated, service_role;

create or replace function public.pedido_vendedor()
returns trigger language plpgsql security definer set search_path to 'public' as $function$
declare v public.vendedores%rowtype; r public.cliente_vendedor%rowtype; dp numeric; oc numeric; tb numeric; rd numeric; mv text;
begin
  if tg_op = 'INSERT' then
    new.vendedor := null; new.comissao_paga := null; new.indicacao_paga := null; new.desc_parceiro := null; new.bz_pct := null;
    select * into r from cliente_vendedor where cliente = new.cliente;
    -- (2026-12-11) venda lançada à mão para cliente ligado (_ligar_passeio): vendedor e divisão já vêm do servidor
    mv := nullif(current_setting('app.venda_vendedor', true), '');
    if mv is not null then
      select * into v from vendedores where user_id = public._vendedor_por_codigo(mv) and ativo;
    end if;
    if v.user_id is null and r.vendedor is not null and r.ate > now() then
      select * into v from vendedores where user_id = r.vendedor and ativo;
    end if;
    if v.user_id is null and new.vendedor_cod is not null then
      select * into v from vendedores where user_id = public._vendedor_por_codigo(new.vendedor_cod) and ativo;
      if v.user_id = r.desvinculado_de then v := null; end if;
    end if;
    if v.user_id = new.cliente then v := null; end if; -- o vendedor não ganha comissão dele mesmo
    if public.e_equipe(new.cliente) then v := null; end if; -- só cliente fica com vendedor (Rodrigo 2026-10-24)
    if v.user_id is null then
      if mv is not null and new.preco_cliente > 0 then new.preco_base := new.preco_cliente; end if; -- sem vendedor: o cliente paga o valor da agenda
      new.vendedor_cod := null; new.acrescimo_pct := null; new.preco_cliente := null;
    else
      new.vendedor := v.user_id; new.vendedor_cod := v.codigo;
      if new.oferta is not null then
        select o.comissao into oc from ofertas o where o.id = new.oferta and o.vendedor = v.user_id and o.comissao is not null;
      end if;
      if mv is not null and new.preco_base > 0 and new.preco_cliente >= new.preco_base then
        -- (2026-12-11) venda manual: preco_cliente = valor da agenda, preco_base = valor - comissão (calculados no _ligar_passeio).
        -- 1º passeio do parceiro: desc_parceiro = tudo que sai da parte da Búzios (preco_base + desc_parceiro = tabela, como no site)
        tb := coalesce(nullif(current_setting('app.venda_tab', true), '')::numeric, public.preco_tabela(new.lancha, new.data, new.horario));
        new.desc_parceiro := case when coalesce(v.parceiro, false) and tb > new.preco_base
          and not exists (select 1 from pedidos p where p.cliente = new.cliente and p.vendedor = v.user_id and p.status in ('pendente', 'aprovado'))
          then tb - new.preco_base end;
        new.acrescimo_pct := round((new.preco_cliente / new.preco_base - 1) * 100, 1);
      else
      -- comissão da Búzios reduzida para este vendedor (Rodrigo 2026-11-10): a base do pedido cai, o banco calcula
      -- (2026-12-24) oferta com valor feita pelo próprio vendedor (horas a mais): a redução já está no valor da oferta
      if not coalesce(v.parceiro, false) and coalesce(v.bz_pct, 100) < 100 and new.preco_base > 0
         and not exists (select 1 from donos d where d.user_id = v.user_id and d.lancha = new.lancha)
         and not exists (select 1 from ofertas o where o.id = new.oferta and o.vendedor = v.user_id and o.valor > 0) then
        tb := public.preco_tabela(new.lancha, new.data, new.horario);
        rd := public._bz_reducao(new.lancha, new.data, new.horario, v.bz_pct);
        if tb > 0 and rd > 0 then
          new.preco_base := tb - rd;
          new.bz_pct := v.bz_pct;
        end if;
      end if;
      if exists (select 1 from donos d where d.user_id = v.user_id and d.lancha = new.lancha) then
        new.preco_cliente := new.preco_base;
        new.acrescimo_pct := case when new.preco_base > 0 then 0 end;
      elsif oc is not null and new.preco_base > 0 then
        -- link do vendedor para este cliente: comissão em R$ combinada, até R$ 1.500 e 30% (Rodrigo 2026-11-02)
        new.preco_cliente := new.preco_base + least(greatest(oc, 0), public._teto_comissao_manual(new.preco_base));
        new.acrescimo_pct := round((new.preco_cliente / new.preco_base - 1) * 100, 1);
      elsif v.parceiro and new.preco_base > 0 and new.oferta is null
         and not exists (select 1 from pedidos p where p.cliente = new.cliente and p.vendedor = v.user_id and p.status in ('pendente', 'aprovado')) then
        -- 1º passeio com o parceiro: o cliente paga a tabela, a comissão do parceiro sai da parte da Búzios (Rodrigo 2026-11-02)
        -- (Rodrigo 2026-11-16) comissão do parceiro paga pelo cliente; o desconto do 1º passeio sai da comissão da Búzios
        tb := least(new.preco_base, coalesce(nullif(public.preco_tabela(new.lancha, new.data, new.horario), 0), new.preco_base));
        -- (Rodrigo 2026-12-11) cliente paga tabela - desconto; a comissão (rd) sai da parte da Búzios, sem tocar no dono
        rd := round(tb * least(greatest(coalesce(v.teto_pct, 5), 0), 10) / 100);
        dp := public._parc_bz_total(new.lancha, new.data, new.horario, tb, v.desc_pct, v.desc_valor, rd);
        new.preco_base := tb - dp;
        new.preco_cliente := new.preco_base + rd;
        new.desc_parceiro := case when dp > 0 then dp end;
        new.acrescimo_pct := round((new.preco_cliente / new.preco_base - 1) * 100, 1);
      else
        -- link do vendedor ou do parceiro: % do vendedor (Rodrigo 2026-11-03); o teto usa a base já reduzida
        new.preco_cliente := case when new.preco_base > 0 then least(greatest(coalesce(new.preco_cliente, new.preco_base), new.preco_base), round(new.preco_base * (1 + least(greatest(coalesce(v.teto_pct, 1), 0), 10) / 100))) end;
        new.acrescimo_pct := case when new.preco_base > 0 then round((new.preco_cliente / new.preco_base - 1) * 100, 1) end;
      end if;
      end if;
      insert into cliente_vendedor (cliente, vendedor, ate)
        values (new.cliente, v.user_id, greatest(now(), coalesce(new.data, current_date)::timestamptz) + interval '24 months')
        on conflict (cliente) do update set vendedor = excluded.vendedor,
          ate = case when cliente_vendedor.vendedor = excluded.vendedor and cliente_vendedor.ate > excluded.ate
                     then cliente_vendedor.ate else excluded.ate end;
    end if;
  elsif not public.e_admin() and coalesce(current_setting('buzios.troca', true), '') <> '1' then
    new.vendedor := old.vendedor; new.vendedor_cod := old.vendedor_cod; new.acrescimo_pct := old.acrescimo_pct;
    new.preco_base := old.preco_base; new.preco_cliente := old.preco_cliente; new.desc_parceiro := old.desc_parceiro;
    new.indicacao_paga := old.indicacao_paga; new.bz_pct := old.bz_pct;
    if coalesce(auth.role(), '') <> 'service_role' then new.comissao_paga := old.comissao_paga; end if;
  end if;
  return new;
end $function$;

create or replace function public.tg_repasse_auto()
returns trigger language plpgsql security definer set search_path to 'public' as $function$
declare a record; neto numeric; tot numeric; r numeric; cv numeric := greatest(coalesce(new.cupom_valor, 0), 0); cd numeric := greatest(coalesce(new.cupom_dono, 0), 0);
begin
  -- Parte do dono preenchida sozinha (2026-11-11): neto do dono (menos a parte do cupom que é dele) menos o que ele recebe no embarque (total pago pelo cliente - sinal).
  -- Só quando ninguém definiu ainda; o administrador pode mudar depois (definir_repasse). Miss Bardot nunca tem repasse.
  if new.repasse_dono is not null or new.lancha = 'miss-bardot' or coalesce(new.sinal_valor,0) <= 0 then return new; end if;
  begin
    select * into a from anotacoes where bloqueio_id = new.bloqueio_id;
    -- (2026-12-24) sem agenda ainda e com horas a mais: líquido com a hora extra, igual ao que o dono viu ao aprovar
    neto := coalesce(a.neto_dono, public._neto_hora_extra(new.lancha, new.data, new.horario, new.hora_ini, new.hora_fim, null), public.preco_neto_tabela(new.lancha, new.data, new.horario));
    -- a.valor (agenda) já é o que o cliente paga, com o cupom descontado (confirmar_pago e _ligar_passeio);
    -- sem agenda ainda, o total do pedido menos o cupom
    tot := coalesce(a.valor, coalesce(new.preco_cliente, new.preco_base) - cv);
    if neto is null or tot is null or neto - least(cd, cv) <= 0 or neto - least(cd, cv) > tot then return new; end if;
    r := round((neto - least(cd, cv)) - (tot - new.sinal_valor), 2);
    if r >= 0 and r <= new.sinal_valor then new.repasse_dono := r + coalesce(new.pesca_neto, 0); end if; -- kits de pesca (2026-12-10): líquido inteiro do dono
  exception when others then return new;
  end;
  return new;
end $function$;

create or replace function public.pedido_cupom_teto()
returns trigger language plpgsql security definer set search_path to 'public' as $function$
declare pr record; base numeric; bz numeric; nt numeric;
begin
  if new.cupom is null or coalesce(new.cupom_valor, 0) <= 0 or new.lancha = 'miss-bardot' then return new; end if;
  if coalesce(new.cupom_dono, 0) >= new.cupom_valor then return new; end if; -- cupom do dono: sai do neto dele, não da comissão
  select * into pr from public._precos_lanc(new.lancha, new.data, new.horario, new.hora_ini, new.hora_fim);
  base := coalesce(nullif(new.preco_base, 0), pr.tab);
  -- (2026-12-24) horas a mais: o líquido do dono também cresce; a parte da Búzios é o que sobra
  nt := coalesce(public._neto_hora_extra(new.lancha, new.data, new.horario, new.hora_ini, new.hora_fim, null), pr.neto);
  if nt is null or nt <= 0 or base is null or base <= 0 then return new; end if;
  bz := greatest(base - nt, 0);
  if new.cupom_valor - coalesce(new.cupom_dono, 0) > bz then
    new.cupom_valor := coalesce(new.cupom_dono, 0) + bz;
  end if;
  if new.cupom_valor <= 0 then new.cupom := null; new.cupom_valor := null; new.cupom_dono := null; end if; -- sem comissão: o cupom fica guardado
  return new;
end $function$;
