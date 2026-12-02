-- publicar: auto
-- 02/12/2026 (Rodrigo): "BR Marina" e "BR Marinas Búzios" são o mesmo lugar; fica só "BR Marina".
-- O nome comprido entrou pela reserva lançada por ordem em 01/12 (Matheus, bloqueio 376 / pedido 143): o painel
-- mostrava a opção duplicada na lista e as mensagens não achavam o link do Maps (a lista de pins usa "BR Marina").
-- Regra: qualquer variação (BR Marinas, BR Marina Búzios, br marinas de buzios...) é gravada como "BR Marina",
-- venha do painel, da ponte/Diretor, do site ou do app. O pin do Maps continua o mesmo. Idempotente.
create or replace function public._embarque_nome(t text) returns text
  language sql immutable set search_path to 'public'
as $f$
  select case when t ~* '^\s*br\s*marinas?(\s*[-,]?\s*(de\s+|em\s+)?b[uú]zios)?\s*$' then 'BR Marina' else t end
$f$;

create or replace function public.tg_embarque_nome() returns trigger
  language plpgsql set search_path to 'public'
as $$
begin
  new.embarque := public._embarque_nome(new.embarque);
  return new;
end $$;
revoke all on function public.tg_embarque_nome() from public, anon, authenticated;

drop trigger if exists a00_embarque_nome on public.anotacoes;
create trigger a00_embarque_nome before insert or update of embarque on public.anotacoes
  for each row execute function public.tg_embarque_nome();
drop trigger if exists a00_embarque_nome on public.pedidos;
create trigger a00_embarque_nome before insert or update of embarque on public.pedidos
  for each row execute function public.tg_embarque_nome();
drop trigger if exists a00_embarque_nome on public.consultas;
create trigger a00_embarque_nome before insert or update of embarque on public.consultas
  for each row execute function public.tg_embarque_nome();

update public.anotacoes set embarque = 'BR Marina' where embarque is distinct from 'BR Marina' and public._embarque_nome(embarque) = 'BR Marina';
update public.pedidos   set embarque = 'BR Marina' where embarque is distinct from 'BR Marina' and public._embarque_nome(embarque) = 'BR Marina';
update public.consultas set embarque = 'BR Marina' where embarque is distinct from 'BR Marina' and public._embarque_nome(embarque) = 'BR Marina';
