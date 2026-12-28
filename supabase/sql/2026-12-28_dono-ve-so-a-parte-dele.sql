-- publicar: auto
-- Rodrigo 28/12/2026: o dono nunca vê o total cobrado do cliente nem a comissão da Búzios.
-- Nos passeios fechados pela Búzios (anotacoes.origem = 'buzios'), a planilha e o passeio do app do dono
-- passam a mostrar só a parte dele: total (neto), quanto recebe antes pela Búzios e quanto cobra no embarque.
-- Parte do dono: neto combinado (anotacoes.neto_dono) > repasse do pedido + resto do embarque > tabela de preços.
create or replace function public.minha_parte_passeios()
returns table(bloqueio_id bigint, parte numeric, antes numeric, embarque numeric)
language sql stable security definer set search_path = public
as $$
  with x as (
    select b.id,
           greatest(coalesce(a.valor, 0) - coalesce(a.sinal, 0), 0)::numeric as emb,
           coalesce(nullif(a.neto_dono, 0),
                    (select p.repasse_dono + greatest(coalesce(a.valor, 0) - coalesce(a.sinal, 0), 0)
                       from public.pedidos p
                      where p.bloqueio_id = b.id and p.status <> 'cancelado' and coalesce(p.repasse_dono, 0) > 0
                      order by (p.status = 'aprovado') desc, p.id desc limit 1),
                    public.preco_neto_tabela(b.lancha, b.data, b.horario))::numeric as neto
      from public.bloqueios b
      join public.anotacoes a on a.bloqueio_id = b.id
     where a.origem = 'buzios'
       and b.data >= current_date - 730
       and b.lancha <> 'miss-bardot'
       and b.lancha in (select d.lancha from public.donos d where d.user_id = auth.uid())
  )
  select x.id, x.neto, x.neto - x.emb, x.emb from x where coalesce(x.neto, 0) > 0;
$$;
revoke all on function public.minha_parte_passeios() from public, anon;
grant execute on function public.minha_parte_passeios() to authenticated;
grant execute on function public.minha_parte_passeios() to service_role;
