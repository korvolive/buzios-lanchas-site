-- publicar: auto
-- Troca de lancha numa consulta ou pedido ainda sem resposta do dono (Rodrigo 23/12/2026, Lyon Lee: Midas -> Miss Bardot).
-- Antes: o pedido de aprovação do dono antigo continuava ligado à consulta. Nos minutos até a aprovação, o link dele mostrava
-- a lancha nova e o botão Aprovar aprovava a consulta da outra lancha; depois de aprovada, ele recebia "a pré-reserva já foi resolvida".
-- Agora: ao trocar a lancha, o pedido de aprovação do dono antigo é desligado da consulta/pedido e marcado como já avisado.
-- O dono antigo não recebe nenhuma mensagem (nem lembrete, nem "resolvida") e o link dele só mostra que o pedido foi resolvido.
-- O dono da lancha nova (se não for reserva automática) recebe o pedido de aprovação normalmente pela função dono-aprovacao.
-- tel_fim também é apagado: assim a função dono-aprovacao não reaproveita essa linha (já marcada como avisada)
-- se o cliente voltar para a lancha antiga; nesse caso o dono recebe um pedido de aprovação novo.
-- Idempotente.

create or replace function public.tg_troca_lancha_solta_dono_antigo()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  if new.lancha is not distinct from old.lancha then return new; end if;
  if tg_table_name = 'consultas' then
    update public.aprovacoes_dono
       set consulta_id = null, tel_fim = null,
           fim_avisado_em = coalesce(fim_avisado_em, now()),
           fim_estado = 'troca_lancha',
           sem_resposta_em = coalesce(sem_resposta_em, now()),
           sem_resposta_envio = coalesce(sem_resposta_envio, 'troca_lancha'),
           motivo_obs = concat_ws(' · ', nullif(motivo_obs, ''), format('consulta %s trocada de %s para %s em %s', old.id, old.lancha, new.lancha, now()))
     where consulta_id = new.id and lancha is distinct from new.lancha and resposta is null;
  else
    update public.aprovacoes_dono
       set pedido_id = null, tel_fim = null,
           fim_avisado_em = coalesce(fim_avisado_em, now()),
           fim_estado = 'troca_lancha',
           sem_resposta_em = coalesce(sem_resposta_em, now()),
           sem_resposta_envio = coalesce(sem_resposta_envio, 'troca_lancha'),
           motivo_obs = concat_ws(' · ', nullif(motivo_obs, ''), format('pedido %s trocado de %s para %s em %s', old.id, old.lancha, new.lancha, now()))
     where pedido_id = new.id and consulta_id is null and lancha is distinct from new.lancha and resposta is null;
  end if;
  return new;
end $$;

revoke all on function public.tg_troca_lancha_solta_dono_antigo() from public, anon, authenticated;

drop trigger if exists zz_troca_lancha_solta_dono_antigo on public.consultas;
create trigger zz_troca_lancha_solta_dono_antigo after update of lancha on public.consultas
  for each row execute function public.tg_troca_lancha_solta_dono_antigo();

drop trigger if exists zz_troca_lancha_solta_dono_antigo on public.pedidos;
create trigger zz_troca_lancha_solta_dono_antigo after update of lancha on public.pedidos
  for each row execute function public.tg_troca_lancha_solta_dono_antigo();
