-- Aplicado à mão (workflow_dispatch), sem publicar: auto.
-- Rodrigo 21/12: cliente da Miss Bardot de 07/01/2027 (bloqueio 377 / pedido 151) -> sinal vira crédito e a data vai à venda.
do $$
declare cid bigint; r public.revendas;
begin
  perform set_config('request.jwt.claims', '{"sub":"e3e83739-cdbc-4b02-b5b2-a6f8b1fd9952","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', 'e3e83739-cdbc-4b02-b5b2-a6f8b1fd9952', true);
  if exists (select 1 from public.revendas where bloqueio_orig = 377) then
    raise notice 'JA_FEITO: revenda do bloqueio 377 já existe';
    return;
  end if;
  if not exists (select 1 from public.bloqueios where id = 377 and lancha = 'miss-bardot' and data = date '2027-01-07') then
    raise exception 'Bloqueio 377 não confere (Miss Bardot 07/01/2027)';
  end if;
  cid := public.virar_credito_revenda(377, date '2027-12-21', null);
  select * into r from public.revendas where credito_id = cid;
  raise notice 'OK credito=% revenda=% valor=% ate=% status=%', cid, r.id, r.valor, r.ate, r.status;
end $$;
