-- 2026-12-28 (reserva 823, Alberto / Menino da Ilha): venda com neto combinado com o dono e cliente de vendedor
-- gravava comissão 0, porque a conta usava o neto da tabela. Agora usa o neto combinado (consultas.neto_garantido)
-- quando houver, e recalcula quando o neto é combinado depois do lançamento.
CREATE OR REPLACE FUNCTION public._consulta_ref_vendedor()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare rv uuid; pv jsonb; hh text; hs numeric; nt numeric; com numeric; dig text;
begin
  if new.criado_por is null or new.vendedor is not null or new.recusada_em is not null then return new; end if;
  if not exists (select 1 from public.papeis_painel where user_id = new.criado_por and papel = 'operador') then return new; end if;
  dig := right(regexp_replace(coalesce(new.telefone, ''), '\D', '', 'g'), 10);
  if length(dig) < 8 then return new; end if;
  rv := public._vendedor_do_tel(new.telefone);  -- (2026-12-11) conta ligada, lead do link/ref ou ref do WhatsApp, 24 meses
  if rv is null then return new; end if;
  hh := new.horario;
  if hh in ('manha', 'tarde') and new.hora_ini is not null and new.hora_fim is not null then
    hs := extract(epoch from (new.hora_fim::time - new.hora_ini::time)) / 3600;
    if hs > 0 and hs <= 3 and public.preco_tabela(new.lancha, new.data, '3h') > 0 then hh := '3h'; end if;
  end if;
  pv := public._preco_vinculo(rv, public._primeiro_com(rv, new.telefone), new.lancha, new.data, hh);
  if pv is null then return new; end if;
  com := (pv->>'comissao')::numeric;
  if new.valor is not null then  -- valor negociado abaixo: a comissão nunca entra no líquido do dono
    -- 28/12: neto combinado com o dono vale primeiro; depois hora extra do dono (18/12); depois tabela. Miss Bardot: tudo é da Búzios
    nt := case when new.lancha <> 'miss-bardot' then coalesce(new.neto_garantido, public._neto_hora_extra(new.lancha, new.data, new.horario, new.hora_ini, new.hora_fim, new.valor), public.preco_neto_tabela(new.lancha, new.data, hh)) end;
    com := least(com, greatest(new.valor - coalesce(nt, 0), 0));
  end if;
  insert into public.consultas_ref (consulta_id, vendedor, comissao) values (new.id, rv, round(com))
    on conflict (consulta_id) do update set vendedor = excluded.vendedor, comissao = excluded.comissao;
  return new;
exception when others then
  return new;  -- nunca impede um lançamento
end $function$;

CREATE OR REPLACE TRIGGER zz_consulta_ref_vendedor AFTER INSERT OR UPDATE OF valor, lancha, data, horario, hora_ini, hora_fim, neto_garantido
  ON public.consultas FOR EACH ROW EXECUTE FUNCTION public._consulta_ref_vendedor();

do $t$
declare r jsonb := '{}'; id1 bigint; tab numeric; nt numeric;
begin
  tab := public.preco_tabela('compostela','2027-02-10','dia'); nt := public.preco_neto_tabela('compostela','2027-02-10','dia');
  r := r || jsonb_build_object('tabela',tab,'neto_tab',nt,'vend',public._vendedor_do_tel('+13653843306'));
  -- A: valor tabela, sem neto combinado
  insert into consultas (chamou,criado_por,lancha,data,horario,pessoas,nome,telefone,lang,valor) values (true,'8b5681a2-732a-4a0b-93a6-43ea0c7ab4d7','compostela','2027-02-10','dia',3,'Teste Ficticio','+13653843306','pt',tab) returning id into id1;
  r := r || jsonb_build_object('A_tabela',(select comissao from consultas_ref where consulta_id=id1));
  -- B: valor abaixo do neto tabela, sem combinado -> 0
  update consultas set valor = nt where id=id1;
  r := r || jsonb_build_object('B_valor_neto',(select comissao from consultas_ref where consulta_id=id1));
  -- C: combinado depois do lançamento (neto - 500)
  update consultas set neto_garantido = nt - 500 where id=id1;
  r := r || jsonb_build_object('C_combinado_depois',(select comissao from consultas_ref where consulta_id=id1));
  delete from consultas where id=id1;
  -- D: combinado já no insert
  insert into consultas (chamou,criado_por,lancha,data,horario,pessoas,nome,telefone,lang,valor,neto_garantido) values (true,'8b5681a2-732a-4a0b-93a6-43ea0c7ab4d7','compostela','2027-02-10','dia',3,'Teste Ficticio','+13653843306','pt',nt,nt-100) returning id into id1;
  r := r || jsonb_build_object('D_combinado_insert',(select comissao from consultas_ref where consulta_id=id1));
  -- E: Miss Bardot sem cap
  insert into consultas (chamou,criado_por,lancha,data,horario,pessoas,nome,telefone,lang,valor) values (true,'8b5681a2-732a-4a0b-93a6-43ea0c7ab4d7','miss-bardot','2027-02-11','dia',3,'Teste Ficticio','+13653843306','pt',public.preco_tabela('miss-bardot','2027-02-11','dia')) returning id into id1;
  r := r || jsonb_build_object('E_mb',(select comissao from consultas_ref where consulta_id=id1));
  raise exception 'RESULTADO %', r;
end $t$;
