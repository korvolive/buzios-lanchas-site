-- publicar: auto
-- Grupo de lanchas lançado pelo painel com VALOR TOTAL (Rodrigo 24/12/2026).
-- O administrador digita o valor total do grupo; o banco compara com a soma das tabelas,
-- e o desconto é dividido igual entre as lanchas, saindo da comissão da Búzios de cada uma
-- (ex.: R$ 200 de desconto em 2 lanchas = R$ 100 em cada). Nunca baixa o líquido do dono:
-- se uma lancha não tem comissão para a parte dela, o que falta vai para as outras; abaixo
-- da soma dos mínimos, recusa. Miss Bardot (comissão 0, lancha da casa) desce até 50% da tabela.
-- O lançamento continua pelo mesmo caminho do Lucas: lancar_grupo_operador (cada lancha com o seu valor).
-- Idempotente (create or replace; funções novas).

create or replace function public._grupo_dividir(p_lanchas text[], p_data date, p_horario text, p_horas numeric, p_total numeric)
returns jsonb
language plpgsql
stable security definer
set search_path to 'public'
as $function$
declare n int := coalesce(cardinality(p_lanchas), 0); i int; l text; hk text;
        tab numeric[] := '{}'; flo numeric[] := '{}'; dado numeric[] := '{}';
        t numeric; nt numeric; stab numeric := 0; sflo numeric := 0; d numeric; resto numeric; k int; sh numeric; g numeric;
        itens jsonb := '[]'::jsonb; nome text;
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

-- prévia para o painel: soma das tabelas, mínimo (líquido dos donos) e como fica cada lancha
create or replace function public.grupo_total_previa(p_lanchas text[], p_data date, p_horario text, p_hora_ini text default null, p_hora_fim text default null, p_total numeric default null)
returns jsonb
language plpgsql
stable security definer
set search_path to 'public'
as $function$
declare hs numeric;
begin
  if not public.e_admin() then raise exception 'Só o administrador'; end if;
  if p_hora_ini is not null and p_hora_fim is not null and public._hora_ok(p_hora_ini) and public._hora_ok(p_hora_fim) then
    hs := extract(epoch from (p_hora_fim::time - p_hora_ini::time)) / 3600;
  end if;
  return public._grupo_dividir(p_lanchas, p_data, p_horario, hs, p_total);
end $function$;

revoke all on function public.grupo_total_previa(text[], date, text, text, text, numeric) from public, anon;
grant execute on function public.grupo_total_previa(text[], date, text, text, text, numeric) to authenticated, service_role;

-- lançar o grupo com valor total: calcula o valor de cada lancha e segue pelo lancar_grupo_operador (o mesmo do Lucas)
create or replace function public.lancar_grupo_total(p_itens jsonb, p_total numeric, p_data date, p_horario text, p_nome text, p_tel text, p_email text, p_lang text,
                                                      p_embarque text default null, p_sinal numeric default null, p_hora_ini text default null, p_hora_fim text default null, p_obs text default null)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare ls text[]; hs numeric; r jsonb; it jsonb; itens jsonb := '[]'::jsonb; nota text; obs2 text; res jsonb;
begin
  if not public.e_admin() then raise exception 'Só o administrador lança grupo com valor total'; end if;
  if p_total is null then raise exception 'Escreva o valor total do grupo'; end if;
  if jsonb_typeof(p_itens) <> 'array' then raise exception 'Lista de lanchas inválida'; end if;
  ls := array(select x->>'lancha' from jsonb_array_elements(p_itens) with ordinality as e(x, o) order by o);
  if (select count(distinct v) from unnest(ls) v) <> cardinality(ls) then raise exception 'Cada lancha só uma vez no grupo'; end if;
  if p_hora_ini is not null and p_hora_fim is not null and public._hora_ok(p_hora_ini) and public._hora_ok(p_hora_fim) then
    hs := extract(epoch from (p_hora_fim::time - p_hora_ini::time)) / 3600;
  end if;
  r := public._grupo_dividir(ls, p_data, p_horario, hs, p_total);
  for it in select x from jsonb_array_elements(p_itens) with ordinality as e(x, o) order by o loop
    itens := itens || jsonb_build_object('lancha', it->>'lancha', 'pessoas', it->'pessoas',
               'valor', (select y->'valor' from jsonb_array_elements(r->'itens') y where y->>'lancha' = it->>'lancha'));
  end loop;
  if (r->>'desconto')::numeric > 0 then
    nota := 'Desconto do grupo R$ ' || to_char((r->>'desconto')::numeric, 'FM999G999') || ' da comissão: '
            || (select string_agg(y->>'nome' || ' R$ ' || to_char((y->>'desconto')::numeric, 'FM999G999'), ', ') from jsonb_array_elements(r->'itens') y);
  end if;
  obs2 := left(concat_ws(' · ', nota, nullif(trim(coalesce(p_obs, '')), '')), 300);
  res := public.lancar_grupo_operador(itens, p_data, p_horario, p_nome, p_tel, p_email, p_lang, p_embarque, p_sinal, p_hora_ini, p_hora_fim, nullif(obs2, ''));
  return res || jsonb_build_object('divisao', r);
end $function$;

revoke all on function public.lancar_grupo_total(jsonb, numeric, date, text, text, text, text, text, text, numeric, text, text, text) from public, anon;
grant execute on function public.lancar_grupo_total(jsonb, numeric, date, text, text, text, text, text, text, numeric, text, text, text) to authenticated, service_role;
