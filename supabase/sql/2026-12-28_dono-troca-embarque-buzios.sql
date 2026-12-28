-- publicar: auto
-- 28/12/2026: o dono da Seafari (Gregorio) não conseguia trocar o embarque de um passeio fechado pela Búzios Lanchas
-- para o Cais dos Pescadores: o app recusava com "Somente a Búzios Lanchas registra passeios fechados pela Búzios Lanchas".
-- Causa: o painel grava a anotação com upsert (POST + merge-duplicates). No upsert o Postgres roda primeiro o gatilho
-- BEFORE INSERT, e a trava_valor_buzios recusava qualquer INSERT com origem 'buzios' de quem não é administrador,
-- mesmo quando a anotação já existe e a gravação vira UPDATE. Assim o dono nunca conseguia salvar nada num passeio
-- da Búzios Lanchas, embora a regra (política "dono altera" + ramo UPDATE da trava) deixe.
-- Correção:
--   1) trava_valor_buzios: INSERT de origem 'buzios' de quem não é administrador passa só quando a anotação já existe
--      (é o upsert que vira UPDATE). No UPDATE a trava de sempre segura origem, valor, sinal e parte do dono.
--      Passeio novo da Búzios lançado pelo dono continua recusado.
--   2) Dono trocou o local de embarque de um passeio da Búzios Lanchas que ainda vai acontecer: grava uma alteração
--      aprovada (antes = local antigo). O robô alteracao-auto da VPS avisa o cliente (e o dono) pelo WhatsApp oficial,
--      igual quando a troca é feita no painel do administrador, para o cliente não ir ao lugar errado.
-- Idempotente.

create or replace function public.trava_valor_buzios()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if public.e_admin() or auth.role() = 'service_role' or current_setting('app.auto_op', true) = '1' then return new; end if;
  -- parte do dono combinada (neto_dono): só o administrador define (revisão 2026-11-12)
  if tg_op = 'UPDATE' then new.neto_dono := old.neto_dono; else new.neto_dono := null; end if;
  if tg_op = 'UPDATE' and old.origem = 'buzios' then
    new.origem := old.origem; new.valor := old.valor; new.sinal := old.sinal;
  elsif new.origem = 'buzios' then
    -- upsert do painel sobre anotação que já existe: vira UPDATE, e lá a trava acima segura os valores (28/12/2026)
    if tg_op = 'INSERT' and exists (select 1 from public.anotacoes x where x.bloqueio_id = new.bloqueio_id) then
      return new;
    end if;
    raise exception 'Somente a Búzios Lanchas registra passeios fechados pela Búzios Lanchas';
  end if;
  return new;
end $$;

create or replace function public.tg_dono_troca_embarque()
returns trigger language plpgsql security definer set search_path = public as $$
declare b record;
begin
  if public.e_admin() or auth.role() = 'service_role' or current_setting('app.auto_op', true) = '1' then return null; end if;
  if old.origem is distinct from 'buzios' then return null; end if;
  if nullif(btrim(coalesce(new.embarque, '')), '') is null or new.embarque is not distinct from old.embarque then return null; end if;
  select * into b from public.bloqueios where id = new.bloqueio_id;
  if b.id is null or b.data < (now() at time zone 'America/Sao_Paulo')::date then return null; end if;
  insert into public.alteracoes_pedidas (bloqueio_id, criado_por, nova_lancha, nova_data, novo_horario, novas_pessoas, novo_valor,
                                         hora_ini, hora_fim, status, resolvido_em, antes, motivo)
    values (b.id, auth.uid(), b.lancha, b.data, b.horario, new.pessoas, new.valor, new.hora_ini, new.hora_fim, 'aprovada', now(),
            jsonb_build_object('lancha', b.lancha, 'data', b.data, 'horario', b.horario, 'pessoas', old.pessoas, 'valor', old.valor,
                               'hora_ini', old.hora_ini, 'hora_fim', old.hora_fim, 'embarque', left(old.embarque, 120)),
            'dono: troca de embarque');
  return null;
end $$;
revoke all on function public.tg_dono_troca_embarque() from public, anon, authenticated;

drop trigger if exists z_dono_troca_embarque on public.anotacoes;
create trigger z_dono_troca_embarque after update of embarque on public.anotacoes
  for each row execute function public.tg_dono_troca_embarque();

-- Conferir
select tgname from pg_trigger where tgrelid = 'public.anotacoes'::regclass and tgname = 'z_dono_troca_embarque';
