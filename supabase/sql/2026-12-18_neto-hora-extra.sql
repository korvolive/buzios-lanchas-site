-- publicar: auto
-- 2026-12-18 (Rodrigo 12:28 BRT, caso Manuel / Vem Verão pedido 331): "todas as vendas com hora extra, o dono tem sim que ganhar pela hora extra".
-- Antes: o líquido do dono era sempre o da tabela do turno (preco_neto_tabela: manhã/tarde 4h, dia 7h); a hora extra cobrada do cliente
-- ficava inteira com a Búzios (tg_repasse_auto e o app usam anotacoes.neto_dono, e sem ele o neto da tabela do turno).
-- Agora: reserva de parceiro (não Miss Bardot) com mais horas que o turno e valor acima da tabela do turno => o dono ganha a hora extra
-- menos a comissão percentual normal daquela lancha: neto = N + round((valor - T) * N / T), com T/N = tabela/neto do turno.
-- Ex.: Vem Verão 06/01 tarde T=2400 N=2000, 14h-19h por R$ 3.000 => neto 2000 + 600*2000/2400 = 2500.
-- Só preenche/atualiza quando o neto_dono está vazio ou ainda é o valor automático anterior (neto combinado à mão não é tocado).
-- Se o neto muda depois que o pedido já tem repasse calculado e ainda não enviado (repasses_pp), o repasse do sinal acompanha a diferença.
-- Desfazer: drop trigger zz_anotacao_neto_hora_extra on public.anotacoes; drop function public.tg_anotacao_neto_hora_extra(); drop function public._neto_hora_extra(text,date,text,text,text,numeric);
create or replace function public._neto_hora_extra(l text, d date, h text, hi text, hf text, v numeric)
returns numeric language plpgsql stable security definer set search_path to 'public' as $$
declare hs numeric; slot numeric; t numeric; n numeric;
begin
  if l is null or l = 'miss-bardot' or v is null or hi is null or hf is null or not (public._hora_ok(hi) and public._hora_ok(hf)) then return null; end if;
  hs := extract(epoch from (hf::time - hi::time)) / 3600;
  slot := case when h in ('manha', 'tarde') then 4 when h = 'dia' then 7 else null end;
  if slot is null or hs <= slot + 0.01 then return null; end if;
  t := public.preco_tabela(l, d, h); n := public.preco_neto_tabela(l, d, h);
  if not (t > 0 and n > 0) or v <= t then return null; end if;
  return n + round((v - t) * n / t);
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
revoke execute on function public._neto_hora_extra(text,date,text,text,text,numeric) from public, anon, authenticated;
grant execute on function public._neto_hora_extra(text,date,text,text,text,numeric) to service_role;
