-- publicar: auto
-- Caso Jones (30/11, 13h28): o dono da Bubbles recusou o dia 29/12 (diária) às 10:41 porque tinha outro cliente, e bloqueou
-- a data (bloqueio 361). O outro cliente desistiu e o dono liberou a Bubbles de novo (falou com o Rodrigo, que pediu para
-- voltar com a reserva do Jones: diária R$ 4.250, líquido do dono R$ 3.900, que já é o líquido de tabela).
-- 1) consultas.reaberta_em: marca que o dono liberou a lancha depois de recusar. A recusa deixa de valer para a ponte (/ler),
--    o briefing do vigia e o lembrete (a VPS ignora recusa com reaberta_em) e para a função recusas_dono_cliente.
-- 2) Apaga o bloqueio 361 do dono (sem pré-reserva, anotação, convite nem pedido ligados), só se ainda for o mesmo.
-- Idempotente.
alter table public.consultas add column if not exists reaberta_em timestamptz;
grant select (reaberta_em) on public.consultas to authenticated;

do $$
begin
  if exists (select 1 from public.bloqueios where id = 361 and lancha = 'bubbles' and data = '2026-12-29' and horario = 'dia')
     and not exists (select 1 from public.anotacoes where bloqueio_id = 361)
     and not exists (select 1 from public.pedidos where bloqueio_id = 361) then
    delete from public.bloqueios where id = 361;
  end if;
  update public.consultas set reaberta_em = now()
   where id = 280 and lancha = 'bubbles' and data = '2026-12-29' and recusada_em is not null and reaberta_em is null;
end $$;

create or replace function public.recusas_dono_cliente(p_tel8 text, p_dias int default 14)
returns table (consulta_id bigint, lancha text, data date, horario text, respondido_em timestamptz,
               envio text, envio_texto text, opcoes jsonb, wa_msg_id text,
               demora_texto text, demora_opcoes jsonb, demora_wa_msg_id text)
language sql stable security definer set search_path to 'public' as $$
  select a.consulta_id, a.lancha, a.data, a.horario, a.respondido_em, a.envio, a.envio_texto, a.opcoes, a.wa_msg_id,
         a.demora_texto, a.demora_opcoes, a.demora_wa_msg_id
    from public.aprovacoes_dono a
   where public.painel_le_atend()
     and p_tel8 ~ '^[0-9]{8}$'
     and a.tel_fim = p_tel8
     and coalesce(a.respondido_em, a.criado_em) > now() - make_interval(days => least(greatest(coalesce(p_dias, 14), 1), 60))
     and (a.resposta = 'recusou' or a.demora_texto is not null)
     -- dono liberou a lancha de novo depois de recusar: a recusa deixa de valer
     and not exists (select 1 from public.consultas c where c.id = a.consulta_id and c.reaberta_em is not null)
   order by coalesce(a.respondido_em, a.criado_em);
$$;
revoke all on function public.recusas_dono_cliente(text, int) from public, anon;
grant execute on function public.recusas_dono_cliente(text, int) to authenticated;
