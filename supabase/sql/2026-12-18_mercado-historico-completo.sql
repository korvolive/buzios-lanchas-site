-- publicar: auto
-- Rodrigo 18/12: o mercado vê TODO o histórico de vendas (antes só 90 dias). Mesma função, sem o limite de data. Idempotente.
create or replace function public.mercado_entregas(p_mercado uuid default null)
returns table (pedido bigint, data date, lancha text, horario text, hora_ini text, hora_fim text, inicio timestamptz, embarque text,
               pessoas int, pago boolean, cliente text, whatsapp text, marinheiro text, marinheiro_wa text,
               neto numeric, itens jsonb, entregue_em timestamptz, repasse text, cancelado boolean)
language plpgsql stable security definer set search_path to 'public' as $$
declare m uuid := coalesce(p_mercado, public._mercado_meu());
begin
  if m is null or not public.pode_mercado(m) then return; end if;
  return query
  select p.id, p.data, l.nome, p.horario,
         coalesce(an.hora_ini, p.hora_ini)::text, coalesce(an.hora_fim, p.hora_fim)::text,
         public.passeio_inicio(p.data, p.horario, coalesce(an.hora_ini, p.hora_ini)::text),
         coalesce(an.embarque, p.embarque), coalesce(an.pessoas, p.pessoas)::int, ok,
         case when ok then coalesce(nullif(btrim(an.cliente), ''), c.nome) end,
         case when ok then coalesce(nullif(btrim(an.telefone), ''), c.whatsapp) end,
         case when ok then coalesce(quem.nome, fr.nome, fx.nome) end,
         case when ok then coalesce(quem.telefone, fr.telefone, fx.telefone) end,
         p.mercado_neto,
         (select coalesce(jsonb_agg(x - 'valor'), '[]'::jsonb) from jsonb_array_elements(coalesce(p.mercado_itens, '[]'::jsonb)) x),
         p.mercado_entregue_em, p.mercado_repasse,
         not ok and not (p.status = 'pendente' and (p.prazo_vencido_em is null or p.comprovante_em is not null))
    from public.pedidos p
    cross join lateral (select p.status = 'aprovado' and p.bloqueio_id is not null and coalesce(p.motivo, '') <> 'credito' as ok) o
    left join public.lanchas l on l.slug = p.lancha
    left join public.anotacoes an on an.bloqueio_id = p.bloqueio_id
    left join public.clientes c on c.user_id = p.cliente
    left join public.marinheiros quem on quem.lancha = p.lancha and quem.user_id = an.marinheiro
    left join public.freelancers fr on fr.user_id = an.marinheiro
    left join lateral (select x.nome, x.telefone from public.marinheiros x where x.lancha = p.lancha and x.fixo order by x.nome limit 1) fx on true
   where p.mercado = m
     and (p.status in ('aprovado', 'pendente'))
   order by p.data, 7;
end $$;
revoke all on function public.mercado_entregas(uuid) from public, anon;
grant execute on function public.mercado_entregas(uuid) to authenticated;
