-- publicar: auto
-- Revisão da hora extra (Rodrigo 28/12/2026: "revisa todo esse sistema aí ... para não ter nenhum erro").
-- Falhas achadas (já existiam antes da regra de 20%, mas agora valem para todas as lanchas):
-- 1) _preco_horas_cliente só somava hora a mais na manhã/tarde. O líquido do dono (_neto_hora_extra) já somava também no
--    turno de dia (7h -> 8h). Agora o preço do cliente soma no dia também: hora a mais = (valor de 7h / 7) x 0,8.
-- 2) _confere_valor_op: pedido lançado pelo atendente SEM valor e com horas a mais saía com o preço do turno normal,
--    enquanto o líquido do dono subia com a hora extra (ex.: Midas tarde 14h-19h: cliente R$ 2.800, dono R$ 2.856).
--    Agora, sem valor, usa o preço com as horas a mais; com valor, o mínimo é o líquido do dono com as horas a mais.
-- 3) _grupo_dividir: grupo no turno de dia com horas a mais não somava a hora extra (preço nem líquido). Agora soma.
-- Reservas já lançadas não mudam. create or replace mantém as permissões.

create or replace function public._preco_horas_cliente(l text, h text, hi text, hf text, base numeric)
returns numeric language plpgsql immutable set search_path to 'public' as $$
declare hs numeric; slot numeric;
begin
  if base is null or base <= 0 or hi is null or hf is null
     or public._hm_min(hi) is null or public._hm_min(hf) is null then return base; end if;
  slot := case when h in ('manha', 'tarde') then 4 when h = 'dia' then 7 else null end;
  if slot is null then return base; end if;
  hs := (public._hm_min(hf) - public._hm_min(hi)) / 60.0;
  if hs <= slot + 0.01 then return base; end if;
  return round(base * (slot + (hs - slot) * 0.8) / slot / 10) * 10;  -- hora extra 20% mais barata em todas as lanchas (Rodrigo 28/12)
end $$;

create or replace function public._confere_valor_op(l text, d date, h text, v numeric)
returns numeric language plpgsql security definer set search_path to 'public' as $$
declare tab numeric; nt numeric; teto numeric; hs numeric; h0 text := h; g public.cotacoes_garantidas; dig text;
        slot numeric; hfx text;
begin
  hs := nullif(current_setting('app.horas_lanc', true), '')::numeric;
  if h in ('manha', 'tarde') then
    if hs > 0 and hs <= 3 and public.preco_tabela(l, d, '3h') > 0 then h := '3h'; end if;
  end if;
  tab := public.preco_tabela(l, d, h); nt := public.preco_neto_tabela(l, d, h);
  -- horas a mais (5h/6h na manhã/tarde, 8h+ no dia): preço e líquido do dono com a hora extra (revisão 28/12)
  slot := case when h in ('manha', 'tarde') then 4 when h = 'dia' then 7 else null end;
  if slot is not null and hs > slot + 0.01 and hs <= 12 then
    hfx := to_char(time '09:00' + make_interval(mins => round(hs * 60)::int), 'HH24:MI');
    if tab > 0 then tab := public._preco_horas_cliente(l, h, '09:00', hfx, tab); end if;
    if nt > 0 and l <> 'miss-bardot' then nt := coalesce(public._neto_hora_extra(l, d, h, '09:00', hfx, null), nt); end if;
  end if;
  dig := nullif(current_setting('app.tel_lanc', true), '');
  if dig is not null then g := public._garantia_cotacao(dig, l, d, h0); end if;
  if g.id is not null and v is null then v := g.valor; end if;
  if v is null then return tab; end if;
  if not (v > 0) then raise exception 'Valor inválido'; end if;
  if tab is null then raise exception 'Essa lancha não tem preço de tabela nessa data. Lance sem valor e o administrador combina'; end if;
  teto := greatest(tab, coalesce(public._teto_cheio(l, d, h), tab), coalesce(g.valor, 0)) * 3;
  if v > teto then raise exception 'O valor (R$ %) parece errado: passa de 3 vezes a tabela (R$ %)', v, tab; end if;
  if g.id is not null and g.neto is not null and (nt is null or g.neto < nt) then
    nt := g.neto;
    perform set_config('app.neto_garantido', g.neto::text, true);
  end if;
  if nt is not null and l <> 'miss-bardot' and v < nt then raise exception 'O valor (R$ %) fica abaixo do mínimo permitido para essa lancha', v; end if;
  return v;
end $$;

create or replace function public._grupo_dividir(p_lanchas text[], p_data date, p_horario text, p_horas numeric, p_total numeric)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $function$
declare n int := coalesce(cardinality(p_lanchas), 0); i int; l text; hk text;
        tab numeric[] := '{}'; flo numeric[] := '{}'; dado numeric[] := '{}';
        t numeric; nt numeric; stab numeric := 0; sflo numeric := 0; d numeric; resto numeric; k int; sh numeric; g numeric;
        itens jsonb := '[]'::jsonb; nome text; hi0 text; hf0 text;
begin
  if n < 2 or n > 5 then raise exception 'O grupo precisa de 2 a 5 lanchas'; end if;
  for i in 1..n loop
    l := p_lanchas[i]; hk := p_horario;
    -- mesma regra do _confere_valor_op: manhã/tarde de até 3 h usa o preço de 3 h, se a lancha tiver
    if p_horario in ('manha','tarde') and p_horas > 0 and p_horas <= 3 and public.preco_tabela(l, p_data, '3h') > 0 then hk := '3h'; end if;
    t := public.preco_tabela(l, p_data, hk);
    select x.nome into nome from public.lanchas x where x.slug = l;
    if nome is null then raise exception 'Lancha não existe'; end if;
    if not (t > 0) then raise exception 'A lancha % não tem preço de tabela nessa data. Lance com o valor de cada lancha', nome; end if;
    nt := public.preco_neto_tabela(l, p_data, hk);
    -- grupo com horas a mais (5h/6h na manhã/tarde desde 24/12; 8h+ no dia desde 28/12): tabela e líquido do dono com a hora extra
    if (p_horario in ('manha','tarde') and p_horas > 4.01) or (p_horario = 'dia' and p_horas > 7.01) then
      hi0 := '09:00'; hf0 := to_char(time '09:00' + make_interval(mins => round(least(p_horas, 12) * 60)::int), 'HH24:MI');
      t := public._preco_horas_cliente(l, p_horario, hi0, hf0, t);
      nt := coalesce(public._neto_hora_extra(l, p_data, p_horario, hi0, hf0, nt), nt);
    end if;
    if l = 'miss-bardot' then nt := ceil(t * 0.5);          -- lancha da casa: sem comissão, desconto sai dela mesma
    else nt := least(coalesce(nt, t), t); end if;          -- parceira: nunca abaixo do neto do dono
    tab := tab || t; flo := flo || nt; dado := dado || 0::numeric;
    stab := stab + t; sflo := sflo + nt;
  end loop;
  if p_total is null then
    d := 0;
  else
    if not (p_total > 0) or p_total > stab * 3 then raise exception 'Valor total do grupo inválido'; end if;
    if round(p_total) < sflo then
      raise exception 'O valor total (R$ %) fica abaixo do mínimo do grupo (R$ %), que é o líquido dos donos', to_char(round(p_total), 'FM999G999'), to_char(sflo, 'FM999G999');
    end if;
    d := stab - round(p_total);
  end if;
  if d > 0 then
    -- divide igual; quem não tem comissão para a sua parte dá o que pode e o resto vai para as outras
    resto := d;
    while resto > 0 loop
      select count(*) into k from generate_subscripts(tab, 1) j where tab[j] - flo[j] - dado[j] > 0;
      exit when k = 0;
      sh := floor(resto / k);
      for i in 1..n loop
        exit when resto <= 0;
        if tab[i] - flo[i] - dado[i] > 0 then
          g := least(greatest(sh, 1), tab[i] - flo[i] - dado[i], resto);
          dado[i] := dado[i] + g; resto := resto - g;
        end if;
      end loop;
    end loop;
    if resto > 0 then raise exception 'Não deu para dividir o desconto sem baixar o líquido dos donos'; end if;
  elsif d < 0 then
    -- total acima da tabela: o a mais também é dividido igual (fica na comissão)
    sh := floor(-d / n);
    for i in 1..n loop
      dado[i] := -(sh + case when i <= (-d - sh * n) then 1 else 0 end);
    end loop;
  end if;
  for i in 1..n loop
    select x.nome into nome from public.lanchas x where x.slug = p_lanchas[i];
    itens := itens || jsonb_build_object('lancha', p_lanchas[i], 'nome', nome, 'tabela', tab[i], 'minimo', flo[i],
                                         'desconto', dado[i], 'valor', tab[i] - dado[i]);
  end loop;
  return jsonb_build_object('itens', itens, 'tabela', stab, 'minimo', sflo, 'desconto', greatest(d, 0),
                            'total', case when p_total is null then stab else round(p_total) end);
end $function$;
