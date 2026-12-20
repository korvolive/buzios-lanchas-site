-- publicar: auto
-- Revisão 20/12: o Réveillon noturno aceita saída de madrugada (22h às 5h) desde o PR 1650, mas
-- lancar_pedido_vendedor ainda exigia saída > entrada e recusava o lançamento do vendedor.
-- Mesma regra do painel (hrsOk): no "noite" a saída pode ser no dia seguinte, até 12h.
-- create or replace (sem drop): as permissões da função ficam como estão. Idempotente.
do $$
declare d text;
begin
  d := pg_get_functiondef('public.lancar_pedido_vendedor(text,date,text,integer,text,text,text,text,text,numeric,numeric,text,text,text)'::regprocedure);
  if position('and p_hora_fim > p_hora_ini))' in d) > 0 then
    d := replace(d, 'and p_hora_fim > p_hora_ini))',
      'and (p_hora_fim > p_hora_ini or (p_horario = ''noite'' and p_hora_fim < p_hora_ini and p_hora_fim <= ''12:00''))))');
    execute d;
  end if;
end $$;
