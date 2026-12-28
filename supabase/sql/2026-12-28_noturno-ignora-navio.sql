-- publicar: auto
-- 2026-12-28 Rodrigo: passeio noturno (31/12, 22h-5h) pode embarcar no Píer do Centro / Porto Veleiro
-- mesmo em dia de navio (o navio sai à tarde). A regra do navio não vale para horario 'noite'.
CREATE OR REPLACE FUNCTION public.tg_embarque_excecao()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare lch text; dt date; hr text; exc text; grp boolean := false;
begin
  if tg_table_name in ('anotacoes', 'consultas') then
    grp := new.grupo is not null;
  end if;
  if tg_table_name = 'anotacoes' then
    if exists (select 1 from public.anotacoes x where x.bloqueio_id = new.bloqueio_id) then return new; end if;
    select b.lancha, b.data, b.horario into lch, dt, hr from public.bloqueios b where b.id = new.bloqueio_id;
  else
    -- pedido ligado a reserva copia o local da anotação (que já passou por aqui, e no grupo tem o local comum)
    if tg_table_name = 'pedidos' then
      if new.bloqueio_id is not null then return new; end if;
    end if;
    lch := new.lancha; dt := new.data; hr := new.horario;
    if tg_op = 'UPDATE' then
      if new.lancha is not distinct from old.lancha and new.data is not distinct from old.data then
        -- só o local mudou (tela regravou): vale só a regra do navio (não vale no noturno)
        if hr is distinct from 'noite' then new.embarque := public._embarque_navio(lch, dt, new.embarque); end if;
        return new;
      end if;
      -- saiu de um dia de navio: o Golfinho era por causa do navio, volta para o local do cadastro
      if not grp and new.embarque is not distinct from old.embarque
         and public._navio_pier_trocado(old.lancha, old.data, old.horario, old.embarque) is not null then
        new.embarque := coalesce(public._embarque_padrao(new.lancha, new.horario), new.embarque);
      end if;
    end if;
  end if;
  if lch is null or dt is null then return new; end if;
  if not grp then
    select e.embarque into exc from public.embarque_excecao e where e.lancha = lch and e.data = dt;
    if exc is not null then new.embarque := exc; end if;
  end if;
  -- noturno (22h-5h): o navio já saiu, o píer está livre (Rodrigo 28/12/2026)
  if hr is distinct from 'noite' then
    new.embarque := public._embarque_navio(lch, dt, new.embarque);
  end if;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.tg_embarque_navio_bloqueio()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare b record; pr text;
begin
  if new.embarque is not distinct from old.embarque then return new; end if;
  pr := public._pier_navio(new.embarque);
  if pr is null then return new; end if;
  select x.lancha, x.data, x.horario into b from public.bloqueios x where x.id = new.bloqueio_id;
  -- noturno: navio já saiu (Rodrigo 28/12/2026)
  if b.horario = 'noite' then return new; end if;
  if b.lancha is null or public._embarque_navio(b.lancha, b.data, new.embarque) is not distinct from new.embarque then return new; end if;
  raise exception 'Tem navio no % nesse dia: esse local está bloqueado. Escolha outro local de embarque.',
    case pr when 'centro' then 'Píer do Centro' else 'Porto Veleiro' end
    using errcode = 'P0001';
end $function$;
