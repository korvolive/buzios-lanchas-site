-- publicar: auto
-- Rodrigo 2026-12-01: o marinheiro fixo vê o valor dos passeios SEMPRE (antes o dono podia marcar "Vê os valores? Não").
-- 1) Trigger em visualizadores: se a pessoa é marinheiro fixo daquela lancha, ver_valores fica true (não dá para desligar).
-- 2) Trigger em marinheiros: quem vira fixo e já está em visualizadores passa a ver os valores.
-- 3) passeios_visualizador: valor e sinal aparecem quando ver_valores OU a pessoa é fixo da lancha.
-- 4) Corrige quem já está gravado. Idempotente.

create or replace function public.vis_fixo_ve_valores()
 returns trigger language plpgsql security definer set search_path to 'public'
as $function$
begin
  if exists (select 1 from public.marinheiros m where m.user_id = new.user_id and m.lancha = new.lancha and m.fixo) then
    new.ver_valores := true;
  end if;
  return new;
end $function$;

drop trigger if exists a1_vis_fixo_ve_valores on public.visualizadores;
create trigger a1_vis_fixo_ve_valores before insert or update on public.visualizadores
  for each row execute function public.vis_fixo_ve_valores();

create or replace function public.mar_fixo_ve_valores()
 returns trigger language plpgsql security definer set search_path to 'public'
as $function$
begin
  if new.fixo then
    update public.visualizadores set ver_valores = true
     where user_id = new.user_id and lancha = new.lancha and ver_valores is distinct from true;
  end if;
  return new;
end $function$;

drop trigger if exists a1_mar_fixo_ve_valores on public.marinheiros;
create trigger a1_mar_fixo_ve_valores after insert or update of fixo on public.marinheiros
  for each row execute function public.mar_fixo_ve_valores();

create or replace function public.passeios_visualizador(l text, de date, ate date)
 returns table(id bigint, lancha text, data date, horario text, anotacoes jsonb)
 language sql stable security definer
 set search_path to 'public'
as $function$
  select b.id, b.lancha, b.data, b.horario,
    case when a.bloqueio_id is null then null else jsonb_build_object('origem',a.origem,'cliente',a.cliente,'telefone',a.telefone,'pessoas',a.pessoas,
      'valor', case when v.ver_valores or fx.fixo then a.valor end, 'sinal', case when v.ver_valores or fx.fixo then a.sinal end, 'obs', a.obs, 'marinheiro', a.marinheiro,
      'embarque', a.embarque, 'ajudante', a.ajudante, 'hora_ini', a.hora_ini, 'hora_fim', a.hora_fim, 'obs_marinheiro', a.obs_marinheiro,
      'status', coalesce(b.status_manual,
                 case when exists (select 1 from public.realizados r where r.bloqueio_id = b.id and r.aconteceu) then 'finalizado'
                     when b.revenda is not null then 'revenda'
                     when coalesce(a.valor,0) > 0 and coalesce(a.sinal,0) >= a.valor then 'pago'
                     when coalesce(a.sinal,0) > 0 then 'confirmada'
                     else 'sinal' end)) end
  from public.bloqueios b
  join public.visualizadores v on v.lancha = b.lancha and v.user_id = auth.uid()
  left join lateral (select true as fixo from public.marinheiros m where m.user_id = auth.uid() and m.lancha = b.lancha and m.fixo limit 1) fx on true
  left join public.anotacoes a on a.bloqueio_id = b.id
  where b.lancha = l and (de is null or b.data >= de) and (ate is null or b.data <= ate)
  order by b.data, b.horario
  limit 400;
$function$;

update public.visualizadores v set ver_valores = true
 where ver_valores is distinct from true
   and exists (select 1 from public.marinheiros m where m.user_id = v.user_id and m.lancha = v.lancha and m.fixo);
