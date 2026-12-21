-- publicar: auto
-- Revisão diária 21/12/2026 (preço da virada, PR de 20/12):
-- 1) virada_teto devolvia o dobro do neto do dono para qualquer pessoa logada: agora só o servidor chama
--    (meus_netos e salvar_virada são security definer e continuam usando por dentro).
-- 2) salvar_virada: sem valor de 7 horas o teto do dobro deixava de valer; agora pede o valor de 7 horas antes.
-- 3) virada desligada também barra quando uma reserva muda para a noite ou de lancha (antes só na criação).
-- 4) função de gatilho do barman sem execute para anon/authenticated (higiene).
-- Idempotente.

revoke execute on function public.virada_teto(text) from public, anon, authenticated;
grant execute on function public.virada_teto(text) to service_role;

create or replace function public.salvar_virada(l text, v integer, ligado boolean)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare a record; tx numeric; mx int := public.virada_teto(l); mudou boolean := false;
begin
  if not exists (select 1 from donos where user_id = auth.uid() and lancha = l) then raise exception 'Só o dono da lancha'; end if;
  if ligado is not null and ligado is distinct from (select virada_on from precos where lancha = l) then
    update precos set virada_on = ligado, atualizado_em = now() where lancha = l;  -- reservas já feitas na virada continuam valendo
    mudou := true;
  end if;
  if v is not null then
    if v % 50 <> 0 then raise exception 'Use valores de R$ 50 em R$ 50'; end if;
    if mx is null or mx <= 0 then raise exception 'Defina antes o seu valor de 7 horas'; end if;
    if v < 500 or v > mx then
      raise exception 'Virada: escolha um valor entre R$ 500 e R$ % (o dobro do seu valor de 7 horas no Réveillon)', replace(to_char(mx, 'FM999,999'), ',', '.');
    end if;
    select * into a from precos_neto where lancha = l and chave = 'virada';
    if a.lancha is null then
      select taxa_pct into tx from precos_neto where lancha = l and chave = 'alta7';
      insert into precos_neto (lancha, chave, neto, ref, taxa_pct, atualizado_em) values (l, 'virada', v, v, tx, now());
      mudou := true;
    elsif a.neto is distinct from v then
      -- a comissão segue a mesma % (taxa_pct), arredondada em R$ 10 para o cliente não ver preço quebrado
      tx := case when a.taxa_pct > 0 then round(round(v * a.taxa_pct / 100 / 10) * 10 * 100.0 / v, 4) else a.taxa_pct end;
      update precos_neto set neto = v, taxa_pct = tx, atualizado_em = now() where lancha = l and chave = 'virada';
      mudou := true;
    end if;
  end if;
  -- sem precos_hist: o "Desfazer" (desfazer_netos) reaplica feriados e % a partir do histórico e apagaria os do dono numa linha só da virada
  return jsonb_build_object('mudou', mudou);
end $function$;
revoke all on function public.salvar_virada(text, integer, boolean) from public, anon;
grant execute on function public.salvar_virada(text, integer, boolean) to authenticated, service_role;

create or replace function public.tg_virada_desligada()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
begin
  if tg_op = 'UPDATE' and new.horario is not distinct from old.horario and new.lancha is not distinct from old.lancha then return new; end if;
  if new.horario = 'noite' and exists (select 1 from public.precos p where p.lancha = new.lancha and p.virada_on = false) then
    raise exception 'Esta embarcação não faz a virada do ano. Escolha outra embarcação.';
  end if;
  return new;
end $function$;
revoke all on function public.tg_virada_desligada() from public, anon, authenticated;
drop trigger if exists virada_desligada on public.consultas;
create trigger virada_desligada before insert or update of horario, lancha on public.consultas for each row execute function public.tg_virada_desligada();
drop trigger if exists virada_desligada on public.pedidos;
create trigger virada_desligada before insert or update of horario, lancha on public.pedidos for each row execute function public.tg_virada_desligada();

revoke all on function public.tg_pedido_barman_lancha() from public, anon, authenticated;
