-- publicar: auto
-- Planilha > Lucro lenta (Rodrigo 15/12): o funil de vendas levava 12 a 15 s porque _pedido_google
-- refazia a busca das consultas do cliente (com _tel8 em cada consulta e no arquivo) para cada visita.
-- Agora o pedido e as chaves das consultas são calculados uma vez só (CTE materialized).
-- Mesmo resultado nos 122 pedidos (conferido 15/12); funil do mês de 12 s para ~0,1 s.
-- create or replace mantém as permissões atuais.
create or replace function public._pedido_google(p_pedido bigint)
 returns boolean
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  with p as materialized (select p.id, p.cliente, p.criado_em, public._tel8(cl.whatsapp) t
               from pedidos p left join clientes cl on cl.user_id = p.cliente where p.id = p_pedido),
  ch as materialized (
    select c.chave from consultas c, p where p.t is not null and public._tel8(c.telefone) = p.t
    union all
    select (a.dados->>'chave')::uuid from consultas_arquivo a, p where p.t is not null and public._tel8(a.telefone) = p.t and a.dados ? 'chave')
  select exists (
    select 1 from rastreio_visitas v, p
     where (v.gclid is not null or v.gbraid is not null or v.wbraid is not null or lower(coalesce(v.utm_source, '')) = 'google')
       and v.criado_em between p.criado_em - interval '30 days' and p.criado_em + interval '1 day'
       and (v.pedido = p.id
            or (p.cliente is not null and v.usuario = p.cliente)
            or (p.t is not null and v.wa_tel8 = p.t)
            or v.consulta in (select chave from ch)))
$function$;
