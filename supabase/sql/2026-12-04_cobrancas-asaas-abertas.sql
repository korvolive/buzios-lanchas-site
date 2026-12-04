-- publicar: auto
-- 2026-12-04 (caso Ana, Spartana 29/12): o aviso "link vencendo" do painel-worker (VPS, sessão de operador) nunca enxergou
-- cobrança Asaas aberta: pagamentos_asaas tem RLS só do administrador e as colunas metodo/criado_em não são lidas pelo painel.
-- Esta rpc devolve só o mínimo para o aviso: pedido, método e hora em que a cobrança foi criada; só cobranças sem pagamento,
-- de pedido pendente, com passeio de hoje em diante. Nada de valor, cliente ou chave. Mesmo guarda das rpcs do painel.
-- Idempotente.
create or replace function public.cobrancas_asaas_abertas()
 returns table(pedido bigint, metodo text, criado_em timestamptz)
 language plpgsql stable security definer
 set search_path to 'public'
as $function$
begin
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false)) then raise exception 'Sem acesso'; end if;
  return query
    select a.pedido::bigint, a.metodo::text, a.criado_em
      from public.pagamentos_asaas a
      join public.pedidos p on p.id = a.pedido
     where a.pago_em is null
       and p.status = 'pendente'
       and p.data >= (now() at time zone 'America/Sao_Paulo')::date
     order by a.criado_em desc
     limit 200;
end
$function$;

revoke all on function public.cobrancas_asaas_abertas() from public, anon;
grant execute on function public.cobrancas_asaas_abertas() to authenticated;
