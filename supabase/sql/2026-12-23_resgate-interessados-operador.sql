-- publicar: auto
-- 23/12/2026: o robô do painel na VPS (painel-worker) entra como operador, não como administrador (e_admin falso).
-- Resgatar interessados: a lista, o histórico e o pedido de envio passam a aceitar também o operador do painel,
-- igual a lancar_reserva_operador. resgate_fila e resgate_marcar já aceitavam. Idempotente.

create or replace function public.resgate_interessados()
 returns table(tel text, nome text, lancha text, data date, horario text, hora_ini text, hora_fim text, valor numeric,
               desconto boolean, cotado_em timestamptz, outras text[])
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select * from public._resgate_candidatos() where (public.e_admin() or coalesce(public.papel_painel() = 'operador', false));
$function$;
revoke execute on function public.resgate_interessados() from public, anon;
grant execute on function public.resgate_interessados() to authenticated, service_role;

create or replace function public.resgates_feitos()
 returns setof public.resgates_interesse
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select * from public.resgates_interesse
   where (public.e_admin() or coalesce(public.papel_painel() = 'operador', false)) and criado_em > now() - interval '7 days'
   order by criado_em desc limit 100;
$function$;
revoke execute on function public.resgates_feitos() from public, anon;
grant execute on function public.resgates_feitos() to authenticated, service_role;

create or replace function public.resgate_pedir(p_tel text, p_data date)
 returns bigint
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare c record; nid bigint; t text := regexp_replace(coalesce(p_tel,''), '\D', '', 'g');
begin
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false)) then raise exception 'sem permissão' using errcode = '42501'; end if;
  select * into c from public._resgate_candidatos() x where x.tel = t and x.data = p_data limit 1;
  if not found then raise exception 'Esse cliente não está mais na lista (data ocupada, já fechou ou já foi resgatado).' using errcode = 'P0001'; end if;
  insert into public.resgates_interesse (tel, lancha, data, horario, hora_ini, hora_fim, valor_cotado, desconto, nome)
  values (c.tel, c.lancha, c.data, c.horario, c.hora_ini, c.hora_fim, c.valor, c.desconto, c.nome)
  on conflict do nothing
  returning id into nid;
  if nid is null then raise exception 'Esse cliente já está na fila de resgate.' using errcode = 'P0001'; end if;
  return nid;
end $function$;
revoke execute on function public.resgate_pedir(text, date) from public, anon;
grant execute on function public.resgate_pedir(text, date) to authenticated, service_role;

