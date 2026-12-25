-- publicar: auto
-- Revisão diária 24/12/2026. Idempotente.
-- 1) pedido_vendedor: oferta COM VALOR e com horário de 5h/6h (hora_ini preenchida) nunca é reescrita para a tabela de 4h
--    pela redução da Búzios do vendedor ligado ao cliente, mesmo quando a oferta é de outro vendedor. Antes o cliente
--    pagava 4h e o dono recebia 6h. Troca feita no texto da função no ar (não apaga outras mudanças).
do $do$
declare d text;
begin
  select pg_get_functiondef('public.pedido_vendedor()'::regprocedure) into d;
  if position('o.id = new.oferta and o.vendedor = v.user_id and o.valor > 0) then' in d) > 0 then
    d := replace(d, 'o.id = new.oferta and o.vendedor = v.user_id and o.valor > 0) then',
                    'o.id = new.oferta and o.valor > 0 and (o.vendedor = v.user_id or o.hora_ini is not null)) then');
    execute d;
  end if;
end $do$;

-- 2) grupo com valor total: com 5h/6h na manhã/tarde, tabela e mínimo (líquido dos donos) contam as horas a mais.
create or replace function public._grupo_dividir(p_lanchas text[], p_data date, p_horario text, p_horas numeric, p_total numeric)
returns jsonb
language plpgsql
stable security definer
set search_path to 'public'
as $function$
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
    -- (revisão 24/12) grupo de 5h/6h na manhã/tarde: tabela e líquido do dono com as horas a mais, como no lançamento de uma lancha só
    if p_horario in ('manha','tarde') and p_horas > 4.01 then
      hi0 := '09:00'; hf0 := to_char(time '09:00' + make_interval(mins => round(p_horas * 60)::int), 'HH24:MI');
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

revoke all on function public._grupo_dividir(text[], date, text, numeric, numeric) from public, anon, authenticated;
grant execute on function public._grupo_dividir(text[], date, text, numeric, numeric) to service_role;

-- 3) aviso do Supabase: search_path fixo
alter function public._golfinho() set search_path = '';
