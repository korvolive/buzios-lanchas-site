-- publicar: auto
-- Caso Jones (30/11): a ponte e o vigia da VPS (login de operador) precisam ler o aviso de recusa do dono que o cliente
-- recebeu (texto, opções e id da mensagem, gravados pela função dono-aprovacao). A tabela aprovacoes_dono só é lida pelo
-- administrador e tem o token do link do dono, que o operador não pode ver. Por isso, em vez de abrir a tabela, esta função
-- devolve só o necessário, para quem tem leitura do atendimento (administrador, auditor ou operador), sem token nem dono.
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
   order by coalesce(a.respondido_em, a.criado_em);
$$;
revoke all on function public.recusas_dono_cliente(text, int) from public, anon;
grant execute on function public.recusas_dono_cliente(text, int) to authenticated;
