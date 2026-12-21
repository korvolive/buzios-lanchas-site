-- só leitura (termina em erro de propósito para mostrar o resultado)
do $$ declare s text; begin
  select format('rev status=%s aviso_venda_em=%s | ultima rodada asaas: %s', r.status, r.aviso_venda_em,
    (select left(content::text, 300) from net._http_response where content::text like '%revendas%' order by id desc limit 1))
    into s from revendas r where bloqueio_orig = 377;
  raise exception 'RESULTADO: %', s;
end $$;
