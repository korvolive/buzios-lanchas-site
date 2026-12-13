-- publicar: auto
-- Caso Nicolas (Miss Bardot 14/12, pedido 281, 12/12/2026): a pré-reserva vencia às 22:00, mas o cliente abriu o checkout de
-- cartão às 21:01. Com a cobrança Asaas aberta, vencer_pre_pedidos pula o pedido, e o cron asaas-expirar só cancelava a
-- cobrança 2 horas depois de criada (23:01). Na prática o prazo andou sozinho de 22:00 para ~23:10.
-- Regra nova (Rodrigo 12/12 "faz"): em pré-reserva (pendente, sinal 0, sem comprovante) a cobrança aberta vale até o prazo da
-- pré-reserva + 10 minutos de tolerância, nunca mais que isso. O prazo vem de _prazo_pre_fim(bloqueios.criado_em, data), a mesma
-- conta de vencer_pre_pedidos (assim estender/prazo curto, que mexem em criado_em, continuam valendo).
-- Pedido que não é pré-reserva continua com a regra antiga (2 horas, ou até pagar_ate se for maior).
-- Só o servidor executa. Idempotente.
create or replace function public.cobrancas_para_expirar(tol interval default interval '10 minutes')
returns table(id bigint, pedido bigint, asaas_id text, pre boolean)
language sql
stable
security definer
set search_path to 'public'
as $function$
  with c as (
    select x.id, x.pedido, x.asaas_id, x.criado_em,
           (select public._prazo_pre_fim(b.criado_em, b.data)
              from public.pedidos p
              join public.bloqueios b on b.id = p.bloqueio_id
              join public.anotacoes a on a.bloqueio_id = b.id
             where p.id = x.pedido and p.status = 'pendente' and a.valor > 0 and coalesce(a.sinal, 0) = 0
               and p.comprovante_em is null and a.comprovante_em is null) as fim_pre,
           (select p.pagar_ate from public.pedidos p where p.id = x.pedido) as pagar_ate
      from public.pagamentos_asaas x
     where x.pago_em is null
  )
  select c.id, c.pedido, c.asaas_id, c.fim_pre is not null
    from c
   where case when c.fim_pre is not null then c.fim_pre + tol < now()
              else c.criado_em < now() - interval '2 hours' and not coalesce(c.pagar_ate > now(), false) end
   order by c.criado_em
   limit 50
$function$;
revoke execute on function public.cobrancas_para_expirar(interval) from public, anon, authenticated;
grant execute on function public.cobrancas_para_expirar(interval) to service_role;
