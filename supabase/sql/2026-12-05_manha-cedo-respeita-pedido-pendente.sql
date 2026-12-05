-- publicar: auto
-- Revisão diária 2026-12-05: a manhã adiantada (9h-13h, #1412) não pode encolher em silêncio a manhã de um cliente
-- que já pediu e viu "10h às 14h". Caso: pedido de manhã pendente, sem pré-reserva (bloqueio) e sem horário anotado,
-- e depois alguém vende a tarde começando às 13h. Antes desta correção o pagamento passava e a reserva saía 9h-13h
-- sem ninguém avisar. Agora, enquanto existir esse pedido, a regra da manhã adiantada não vale para o dia: a manhã
-- conta como 10h-14h, o pagamento acusa "ocupada" e o administrador resolve (comportamento de antes do #1412).
-- Pedidos que já nascem com horário (site depois do ajuste, vendedor, pré-reserva com anotação) não são afetados.
-- Sem dado de cliente; idempotente.

create or replace function public._manha_cedo(p_lancha text, p_data date, p_ignorar bigint default null)
returns int4range language sql stable security definer set search_path = public as $$
  select int4range(s - 240, s) from (
    select min(public._hm_min(a.hora_ini)) s
      from public.bloqueios b join public.anotacoes a on a.bloqueio_id = b.id
     where b.lancha = p_lancha and b.data = p_data and b.revenda is null and b.horario = 'tarde'
       and b.id is distinct from p_ignorar and public._hm_min(a.hora_fim) is not null
  ) t
  where p_lancha <> 'miss-bardot' and t.s >= 780 and t.s < 840
    and not exists (select 1 from public.bloqueios o where o.lancha = p_lancha and o.data = p_data and o.revenda is null
                     and o.horario in ('manha', 'dia') and o.id is distinct from p_ignorar)
    -- pedido de manhã ainda pendente, sem pré-reserva e sem horário: o cliente contou com 10h-14h
    and not exists (select 1 from public.pedidos q where q.lancha = p_lancha and q.data = p_data and q.horario = 'manha'
                     and q.status = 'pendente' and q.bloqueio_id is null and q.prazo_vencido_em is null
                     and public._hm_min(q.hora_ini) is null)
$$;
revoke all on function public._manha_cedo(text, date, bigint) from public, anon, authenticated;
