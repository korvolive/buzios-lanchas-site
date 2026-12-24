-- publicar: auto
-- Fotógrafo e barman ocupam lugar também DEPOIS de escolhidos (Rodrigo 24/12: "tem que ser tudo integrado para não ter erro").
-- Ao escolher, os gatilhos pedido_fotografo e pedido_barman já conferem pessoas + extras <= capacidade da lancha.
-- Faltava: pedido que JÁ TEM fotógrafo/barman e depois sobe o número de pessoas (aprovar_alteracao, painel, Lucas)
-- ou troca para uma lancha menor (mover_passeio). Isso passava sem conferir (o fotógrafo nunca era conferido e o
-- barman só para quem não é administrador). Este gatilho confere para todos, inclusive administrador: é lugar a bordo.
-- Roda depois dos dois gatilhos de escolha (ordem alfabética), então o que eles já recusam continua com o mesmo erro.
-- A mensagem começa com o código (FOTOGRAFO_LOTACAO / BARMAN_LOTACAO): site, /pagar/ e as funções que traduzem o erro seguem iguais.

create or replace function public.tg_pedido_extras_lotacao()
returns trigger language plpgsql security definer set search_path to 'public' as $$
declare cap int; extras int; quem text; maxp int;
begin
  if new.fotografo is null and new.barman is null then return new; end if;
  if coalesce(new.status, '') in ('cancelado', 'recusado') then return new; end if;
  -- só quando ficou mais apertado: mais pessoas, outra lancha, ou extra novo
  if tg_op = 'UPDATE'
     and coalesce(new.pessoas, 0) <= coalesce(old.pessoas, 0)
     and new.lancha is not distinct from old.lancha
     and (new.fotografo is null or old.fotografo is not null)
     and (new.barman is null or old.barman is not null) then
    return new;
  end if;
  cap := public.lancha_capacidade(new.lancha);
  if cap is null then return new; end if;
  extras := (case when new.fotografo is not null then 1 else 0 end) + (case when new.barman is not null then 1 else 0 end);
  if coalesce(new.pessoas, 0) + extras <= cap then return new; end if;
  maxp := greatest(cap - extras, 0);
  quem := case when new.fotografo is not null and new.barman is not null then 'o fotógrafo e o barman ocupam 2 lugares'
               when new.fotografo is not null then 'o fotógrafo ocupa 1 lugar' else 'o barman ocupa 1 lugar' end;
  raise exception '%', (case when new.fotografo is not null then 'FOTOGRAFO_LOTACAO' else 'BARMAN_LOTACAO' end)
    || ': Não cabe: a lancha leva até ' || cap || ' pessoas e ' || quem || '. Com isso, vão no máximo ' || maxp
    || ' pessoas. Diminua as pessoas ou tire o extra antes.';
end $$;


drop trigger if exists pedido_lotacao_extras on public.pedidos;
create trigger pedido_lotacao_extras before insert or update on public.pedidos
  for each row execute function public.tg_pedido_extras_lotacao();
