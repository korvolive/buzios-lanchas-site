-- publicar: auto
-- 08/12/2026 (vigia pix-auto, Rodrigo: qualquer cliente que nao consegue pagar resolvido sozinho).
-- Pix COM VENCIMENTO ja gerado no link e ainda aberto que cobre o pedido (pedido principal ou parte de um grupo).
-- So leitura. O vigia manda o payload ao cliente (sem chave: pagamento pela chave nao casa com essa cobranca).
create or replace function public.pix_vencimento_aberto(p_pedido bigint)
returns table(pedido bigint, valor numeric, pix_payload text, pedidos bigint[], criado_em timestamptz)
language sql stable security definer set search_path to 'public' as $$
  select r.pedido, r.valor, r.pix_payload,
         coalesce((select array_agg((e->>'pedido')::bigint) from jsonb_array_elements(case when jsonb_typeof(r.partes) = 'array' then r.partes else '[]'::jsonb end) e), array[r.pedido]),
         r.criado_em
    from public.pagamentos_asaas r
   where public.painel_le_atend()
     and r.metodo = 'pix' and r.pago_em is null and r.pix_payload is not null and r.status = 'PENDING'
     and (r.pedido = p_pedido
          or (jsonb_typeof(r.partes) = 'array' and exists (select 1 from jsonb_array_elements(r.partes) e where (e->>'pedido')::bigint = p_pedido)))
     and not exists (select 1 from public.pagamentos_pp c where c.pedido = r.pedido and c.pago_em is not null)
   order by r.criado_em desc
   limit 1;
$$;
revoke all on function public.pix_vencimento_aberto(bigint) from public, anon;
grant execute on function public.pix_vencimento_aberto(bigint) to authenticated;
