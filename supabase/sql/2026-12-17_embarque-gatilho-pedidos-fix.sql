-- publicar: auto
-- 2026-12-17: correção urgente do PR 1585. O gatilho a0_embarque_periodo também roda em INSERT de pedidos, e pedidos não tem
-- a coluna "grupo": o teste "new.grupo" dava erro (record new has no field grupo) e TODO pedido novo falhava ao ser criado
-- (achado pelo teste diário do grupo 17/12 ~19h UTC: aprovação sem pedido). Agora o teste do grupo fica num if separado.
-- create or replace com a mesma assinatura: as permissões continuam. Idempotente.

create or replace function public.tg_embarque_periodo()
 returns trigger language plpgsql security definer set search_path to 'public' as $function$
declare lch text; hr text;
begin
  -- grupo: o embarque comum já foi escolhido pelo lancar_grupo_operador (todas as lanchas no mesmo local)
  -- (if separado: pedidos não tem a coluna grupo, e o plpgsql avalia new.grupo mesmo depois de um "and" falso)
  if tg_table_name in ('anotacoes', 'consultas') then
    if new.grupo is not null and nullif(btrim(coalesce(new.embarque, '')), '') is not null then return new; end if;
  end if;
  if tg_table_name = 'anotacoes' then
    -- edição de passeio que já existe (upsert do painel): o local escolhido fica
    if exists (select 1 from public.anotacoes x where x.bloqueio_id = new.bloqueio_id) then return new; end if;
    select b.lancha, b.horario into lch, hr from public.bloqueios b where b.id = new.bloqueio_id;
  else
    if tg_table_name = 'pedidos' then
      if new.bloqueio_id is not null then return new; end if;
    end if;
    lch := new.lancha; hr := new.horario;
  end if;
  if lch is null then return new; end if;
  if hr in ('manha', 'tarde') then
    new.embarque := coalesce(public._embarque_periodo(lch, hr, new.embarque), new.embarque);
  end if;
  if nullif(btrim(coalesce(new.embarque, '')), '') is null then
    new.embarque := public._embarque_padrao(lch, hr);
  end if;
  return new;
end $function$;
