-- publicar: auto
-- Rodrigo 2026-12-03: no formulário de lançar passeio, o campo Cliente vira busca. Ao digitar, aparecem os clientes que já existem
-- (nome sem acento e com grafia parecida: Clarice = Clarisse, Tiago = Thiago, Luiz = Luis; também por pedaço do WhatsApp ou do e-mail).
-- Ao tocar, o painel preenche WhatsApp, DDI e e-mail. Quem não aparece continua sendo cadastrado como cliente novo, como antes.
-- Quem vê o quê:
--   administrador, operador e auditor: contas de clientes (com e-mail real) + clientes de todos os passeios lançados;
--   dono: só os clientes dos passeios das lanchas que ele mesmo pode editar, sem e-mail (igual ao que ele já vê no painel).
-- Idempotente.

-- chave "fonética" simples do nome, para tolerar acento e grafia parecida
create or replace function public._nome_chave(x text)
 returns text
 language sql immutable
 set search_path to 'public'
as $function$
  select regexp_replace(
           regexp_replace(
             regexp_replace(
               regexp_replace(
                 regexp_replace(
                   regexp_replace(
                     regexp_replace(
                       regexp_replace(public.sem_acento(replace(replace(lower(coalesce(x,'')), 'ç', 's'), 'Ç', 's')),
                       'ph', 'f', 'g'),
                     'h', '', 'g'),
                   'y', 'i', 'g'),
                 'k', 'c', 'g'),
               'w', 'v', 'g'),
             'c([ei])', 's\1', 'g'),
           'z', 's', 'g'),
         '([a-z])\1+', '\1', 'g');
$function$;

drop function if exists public.buscar_clientes(text);
create function public.buscar_clientes(q text)
 returns table(nome text, telefone text, email text, conta boolean, passeios integer, ultima date, lancha text)
 language plpgsql stable security definer
 set search_path to 'public'
as $function$
declare
  qq text := left(btrim(coalesce(q,'')), 60);
  dig text := coalesce(public._dig(qq), '');
  toks text[];
  tudo boolean := public.painel_le_atend();
  mail text := lower(qq);
begin
  if auth.uid() is null or length(qq) < 2 then return; end if;
  select coalesce(array_agg(public._nome_chave(t)) filter (where public._nome_chave(t) <> ''), '{}')
    into toks from regexp_split_to_table(regexp_replace(qq, '[^[:alpha:][:space:]]', ' ', 'g'), '\s+') t;
  if cardinality(toks) = 0 and length(dig) < 4 and position('@' in qq) = 0 then return; end if;

  return query
  with base as (
    -- passeios lançados (o dono só vê os das lanchas dele)
    select a.cliente nm, public._dig(a.telefone) d, null::text em, a.cliente_conta conta_id, b.data dt, b.lancha la, a.atualizado_em em_ts
      from anotacoes a join bloqueios b on b.id = a.bloqueio_id
      where coalesce(btrim(a.cliente),'') <> '' and (tudo or public.pode_editar(b.lancha))
    union all
    -- contas de clientes (só administrador, operador e auditor)
    select c.nome, public._dig(c.whatsapp), case when u.email ilike '%@sem-email.%' then null else lower(u.email) end, c.user_id, null::date, null::text, c.criado_em
      from clientes c left join auth.users u on u.id = c.user_id
      where tudo and coalesce(btrim(c.nome),'') <> ''
  ),
  hit as (
    select x.*, coalesce(right(x.d, 10), 'n:' || public._nome_chave(x.nm)) k
      from base x
      where (cardinality(toks) > 0 and not exists (
               select 1 from unnest(toks) qt
                where not exists (select 1 from regexp_split_to_table(public._nome_chave(x.nm), '\s+') nt where nt like qt || '%')))
         or (length(dig) >= 4 and x.d like '%' || dig || '%')
         or (tudo and length(mail) >= 3 and position('@' in mail) > 0 and x.em like '%' || mail || '%')
         or (tudo and length(mail) >= 4 and cardinality(toks) = 1 and x.em like mail || '%')
  ),
  -- agrupa a mesma pessoa (mesmo WhatsApp) e junta os dados de todas as linhas dela
  grp as (
    select h.k from hit h group by h.k
  ),
  tudo_k as (
    select x.*, coalesce(right(x.d, 10), 'n:' || public._nome_chave(x.nm)) k from base x
  )
  select
    -- nome: o do passeio mais recente (o que o cliente informou), senão o da conta
    (select t.nm from tudo_k t where t.k = g.k order by (t.dt is null), t.dt desc nulls last, t.em_ts desc nulls last limit 1),
    (select '+' || t.d from tudo_k t where t.k = g.k and t.d is not null order by (t.dt is null), t.dt desc nulls last limit 1),
    (select t.em from tudo_k t where t.k = g.k and t.em is not null limit 1),
    exists (select 1 from tudo_k t where t.k = g.k and t.conta_id is not null),
    (select count(*)::int from tudo_k t where t.k = g.k and t.dt is not null),
    (select max(t.dt) from tudo_k t where t.k = g.k),
    (select t.la from tudo_k t where t.k = g.k and t.dt is not null order by t.dt desc limit 1)
  from grp g
  order by (select max(t.dt) from tudo_k t where t.k = g.k) desc nulls last
  limit 6;
end;
$function$;

revoke all on function public.buscar_clientes(text) from public, anon;
grant execute on function public.buscar_clientes(text) to authenticated;
