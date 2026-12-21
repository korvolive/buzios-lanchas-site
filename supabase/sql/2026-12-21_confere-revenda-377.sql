-- só leitura (termina em erro de propósito para mostrar o resultado)
do $$
declare s text;
begin
  select string_agg(format('rev=%s cred=%s valor=%s ate=%s st=%s | ped151=%s/%s | bloq377=%s | credito=%s %s ate %s cli=%s | chat=%s',
    r.id, r.credito_id, r.valor, r.ate, r.status,
    (select status from pedidos where id=151), (select motivo from pedidos where id=151),
    (select count(*) from bloqueios where id=377),
    c.id, c.valor, c.valido_ate, c.cliente,
    (select count(*) from mensagens m where m.sistema like 'credito:revenda%')), ' ; ')
    into s from revendas r join creditos c on c.id=r.credito_id where r.bloqueio_orig=377;
  raise exception 'RESULTADO: %', coalesce(s,'nada');
end $$;
