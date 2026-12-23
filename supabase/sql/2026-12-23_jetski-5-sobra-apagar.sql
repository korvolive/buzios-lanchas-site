-- publicar: auto
-- Rodrigo 23/12: o Joel tem só 4 jet skis (Passeio 1 a 4). Apaga o 5º espaço vazio ("Jet ski 5"), que fazia o painel mostrar "1 de 5".
-- Só apaga se continua vazio, escondido e sem nenhum uso/pedido.
delete from public.jetskis j
 where j.id = '58d70f76-4cfe-4baf-bf52-a95acfe75a10' and j.nome = 'Jet ski 5' and j.oculto
   and coalesce(jsonb_array_length(j.fotos), 0) = 0
   and not exists (select 1 from public.jetski_usos u where u.jetski = j.id)
   and not exists (select 1 from public.pedidos p where p.jetski = j.id);
