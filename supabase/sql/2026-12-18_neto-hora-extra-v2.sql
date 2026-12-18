-- publicar: auto
-- 2026-12-18 v2 (Rodrigo 12:38-12:39 BRT): substitui a v1 (PR 1607).
-- 1) Líquido do dono com hora extra = neto do turno proporcional às horas: neto = round(N * horas / horas_do_turno)
--    (manhã/tarde = 4h, dia = 7h). Ex.: Vem Verão 06/01 tarde N=2000, 14h-19h (5h) => 2000 * 5/4 = 2500.
--    A Búzios ganha sobre a hora extra o mesmo % do turno; desconto da Búzios não mexe no dono. Miss Bardot é da casa (sem dono).
--    Só preenche/atualiza quando o neto_dono está vazio ou ainda é o automático anterior (neto combinado à mão fica).
--    Se o neto muda depois que o repasse do sinal foi calculado e ainda não enviado (repasses_pp), o repasse acompanha a diferença.
-- 2) Horário: com hora_ini/hora_fim, o passeio fica entre 9h e 19h (manhã pode começar 9h, tarde pode ir até 19h),
--    exceto noite e Réveillon (27/12 a 05/01). Vale ao lançar ou ao mudar hora_ini/hora_fim (consultas e anotacoes).
-- Desfazer: drop trigger zz_anotacao_neto_hora_extra on public.anotacoes; drop trigger a00_hora_extra_janela on public.anotacoes;
--   drop trigger a00_hora_extra_janela on public.consultas; drop function public.tg_anotacao_neto_hora_extra(); drop function public.tg_hora_extra_janela();
--   drop function public._neto_hora_extra(text,date,text,text,text,numeric); drop function public._hora_extra_janela_ok(date,text,text,text);
create or replace function public._neto_hora_extra(l text, d date, h text, hi text, hf text, v numeric)
returns numeric language plpgsql stable security definer set search_path to 'public' as $$
declare hs numeric; slot numeric; n numeric;
begin
  if l is null or l = 'miss-bardot' or hi is null or hf is null or not (public._hora_ok(hi) and public._hora_ok(hf)) then return null; end if;
  hs := extract(epoch from (hf::time - hi::time)) / 3600;
  slot := case when h in ('manha', 'tarde') then 4 when h = 'dia' then 7 else null end;
  if slot is null or hs <= slot + 0.01 then return null; end if;
  n := public.preco_neto_tabela(l, d, h);
  if not (n > 0) then return null; end if;
  return round(n * hs / slot);
end $$;

create or replace function public.tg_anotacao_neto_hora_extra() returns trigger language plpgsql security definer set search_path to 'public' as $$
declare b record; novo numeric; antigo numeric; dif numeric;
begin
  if new.origem is distinct from 'buzios' then return new; end if;
  select lancha, data, horario into b from public.bloqueios where id = new.bloqueio_id;
  if b.lancha is null or b.lancha = 'miss-bardot' then return new; end if;
  novo := public._neto_hora_extra(b.lancha, b.data, b.horario, new.hora_ini, new.hora_fim, new.valor);
  if tg_op = 'INSERT' then
    if new.neto_dono is null and novo is not null then new.neto_dono := novo; end if;
    return new;
  end if;
  antigo := public._neto_hora_extra(b.lancha, b.data, b.horario, old.hora_ini, old.hora_fim, old.valor);
  -- só mexe se o neto estava vazio ou era o automático anterior (neto combinado à mão fica)
  if not (old.neto_dono is null or (antigo is not null and old.neto_dono = antigo)) then return new; end if;
  if new.neto_dono is distinct from old.neto_dono then return new; end if;  -- quem atualizou já definiu o neto
  if novo is not distinct from old.neto_dono then return new; end if;
  dif := coalesce(novo, public.preco_neto_tabela(b.lancha, b.data, b.horario)) - coalesce(old.neto_dono, public.preco_neto_tabela(b.lancha, b.data, b.horario));
  new.neto_dono := novo;
  if dif is not null and dif <> 0 then
    update public.pedidos p set repasse_dono = greatest(0, p.repasse_dono + dif)
     where p.bloqueio_id = new.bloqueio_id and p.status in ('pendente', 'aprovado') and p.repasse_dono is not null
       and not exists (select 1 from public.repasses_pp r where r.pedido = p.id);
  end if;
  return new;
exception when others then
  raise warning 'neto hora extra (bloqueio %): %', new.bloqueio_id, sqlerrm;  -- nunca derruba a reserva
  return new;
end $$;

drop trigger if exists zz_anotacao_neto_hora_extra on public.anotacoes;
create trigger zz_anotacao_neto_hora_extra before insert or update of valor, hora_ini, hora_fim on public.anotacoes
  for each row execute function public.tg_anotacao_neto_hora_extra();

-- janela de horário: 9h às 19h, exceto noite e Réveillon (27/12 a 05/01)
create or replace function public._hora_extra_janela_ok(d date, h text, hi text, hf text)
returns boolean language sql immutable set search_path to 'public' as $$
  select hi is null or hf is null or not (public._hora_ok(hi) and public._hora_ok(hf)) or h = 'noite'
      or (extract(month from d) = 12 and extract(day from d) >= 27) or (extract(month from d) = 1 and extract(day from d) <= 5)
      or (hi::time >= time '09:00' and hf::time <= time '19:00' and hf::time > hi::time)
$$;
create or replace function public.tg_hora_extra_janela() returns trigger language plpgsql security definer set search_path to 'public' as $$
declare d date; h text;
begin
  if tg_op = 'UPDATE' and new.hora_ini is not distinct from old.hora_ini and new.hora_fim is not distinct from old.hora_fim then return new; end if;
  if tg_table_name = 'anotacoes' then select b.data, b.horario into d, h from public.bloqueios b where b.id = new.bloqueio_id;
  else d := new.data; h := new.horario; end if;
  if d is not null and not public._hora_extra_janela_ok(d, h, new.hora_ini, new.hora_fim) then
    raise exception 'Horário fora do permitido: das % às %. O passeio fica entre 9h e 19h (manhã pode começar às 9h, tarde pode ir até 19h), exceto noite e Réveillon.', new.hora_ini, new.hora_fim;
  end if;
  return new;
end $$;
drop trigger if exists a00_hora_extra_janela on public.anotacoes;
create trigger a00_hora_extra_janela before insert or update of hora_ini, hora_fim on public.anotacoes
  for each row execute function public.tg_hora_extra_janela();
drop trigger if exists a00_hora_extra_janela on public.consultas;
create trigger a00_hora_extra_janela before insert or update of hora_ini, hora_fim on public.consultas
  for each row execute function public.tg_hora_extra_janela();

revoke execute on function public._neto_hora_extra(text,date,text,text,text,numeric) from public, anon, authenticated;
grant execute on function public._neto_hora_extra(text,date,text,text,text,numeric) to service_role;
revoke execute on function public._hora_extra_janela_ok(date,text,text,text) from public, anon, authenticated;
grant execute on function public._hora_extra_janela_ok(date,text,text,text) to service_role;
