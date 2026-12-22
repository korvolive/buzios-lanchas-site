-- publicar: auto
-- 22/12/2026 (Rodrigo): a Les Zuzu embarca no Píer do Golfinho (4h) e Porto Veleiro/Marine Canal (7h). O dono conseguiu
-- autorização da BR Marina SÓ para 30/12/2026. A cliente da tarde já está na BR Marina (pedido 383); quem fechar a manhã
-- desse dia tem que cair automaticamente na BR Marina também. Fora dessa data, tudo como estava.
-- Solução: exceção de embarque por lancha + data (vale para qualquer horário daquele dia).
--   (pedido já ligado a reserva do painel copia o local da anotação, então não é mexido aqui)
--   - Reserva nova (consulta, pedido do site/Lucas, reserva do painel) nesse dia nasce com o local da exceção.
--   - Pedido/consulta que muda de data/lancha para esse dia também pega o local da exceção.
--   - O site lê a tabela e mostra só esse local na data (sem deixar escolher outro).
--   - Grupo (2+ lanchas) não muda: o local comum é escolhido no lançamento.
-- A exceção some sozinha depois da data (o site e o gatilho só olham a data exata). Idempotente.

create table if not exists public.embarque_excecao (
  lancha text not null references public.lanchas(slug) on delete cascade,
  data date not null,
  embarque text not null check (length(btrim(embarque)) between 2 and 120),
  motivo text,
  criado_em timestamptz not null default now(),
  primary key (lancha, data)
);
alter table public.embarque_excecao enable row level security;
-- leitura pública (é o mesmo dado que a página da lancha já mostra: lancha, data e local); escrita só servidor/admin
drop policy if exists "embarque_excecao: todos leem" on public.embarque_excecao;
create policy "embarque_excecao: todos leem" on public.embarque_excecao for select using (true);
drop policy if exists "embarque_excecao: admin escreve" on public.embarque_excecao;
create policy "embarque_excecao: admin escreve" on public.embarque_excecao for all using (public.e_admin()) with check (public.e_admin());
revoke all on public.embarque_excecao from anon, authenticated;
grant select on public.embarque_excecao to anon, authenticated;
grant insert, update, delete on public.embarque_excecao to authenticated;
grant all on public.embarque_excecao to service_role;

create or replace function public.tg_embarque_excecao()
returns trigger language plpgsql security definer set search_path to 'public' as $function$
declare lch text; dt date; exc text;
begin
  if tg_table_name in ('anotacoes', 'consultas') then
    if new.grupo is not null then return new; end if;
  end if;
  if tg_table_name = 'anotacoes' then
    if exists (select 1 from public.anotacoes x where x.bloqueio_id = new.bloqueio_id) then return new; end if;
    select b.lancha, b.data into lch, dt from public.bloqueios b where b.id = new.bloqueio_id;
  else
    -- pedido ligado a reserva copia o local da anotação (que já passou por aqui, e no grupo tem o local comum)
    if tg_table_name = 'pedidos' then
      if new.bloqueio_id is not null then return new; end if;
    end if;
    if tg_op = 'UPDATE' and new.lancha is not distinct from old.lancha and new.data is not distinct from old.data then return new; end if;
    lch := new.lancha; dt := new.data;
  end if;
  if lch is null or dt is null then return new; end if;
  select e.embarque into exc from public.embarque_excecao e where e.lancha = lch and e.data = dt;
  if exc is not null then new.embarque := exc; end if;
  return new;
end $function$;
revoke all on function public.tg_embarque_excecao() from public, anon, authenticated;

-- a1_ roda depois do a0_embarque_periodo (ordem alfabética), então a exceção vence o padrão do cadastro
drop trigger if exists a1_embarque_excecao on public.anotacoes;
create trigger a1_embarque_excecao before insert on public.anotacoes for each row execute function public.tg_embarque_excecao();
drop trigger if exists a1_embarque_excecao on public.consultas;
create trigger a1_embarque_excecao before insert or update of lancha, data on public.consultas for each row execute function public.tg_embarque_excecao();
drop trigger if exists a1_embarque_excecao on public.pedidos;
create trigger a1_embarque_excecao before insert or update of lancha, data on public.pedidos for each row execute function public.tg_embarque_excecao();

-- a única exceção pedida: Les Zuzu, 30/12/2026, BR Marina (manhã e tarde)
insert into public.embarque_excecao (lancha, data, embarque, motivo)
values ('les-zuzu', '2026-12-30', 'BR Marina', 'Dono conseguiu autorização da BR Marina só para esse dia (Rodrigo 22/12/2026)')
on conflict (lancha, data) do update set embarque = excluded.embarque, motivo = excluded.motivo;
