-- publicar: auto
-- Revisão com o Fable (Rodrigo 21/12/2026, fim de tarde): revenda da data e horas do passeio.
--  1) revenda do Réveillon noturno ('noite') NÃO é vendida por uma diária: a diária (10h-17h) só cobre manhã e tarde.
--     Antes, alguém pagando a diária de 31/12 encerrava o crédito e devolvia o sinal da virada com a noite ainda sem vender.
--  2) diária que compra duas revendas (manhã e tarde): o repasse do comprador desconta a soma, não só a maior
--  3) trava do repasse do pedido antigo só enquanto a revenda está ativa ou vendida (expirada/cancelada: o administrador acerta)
--  4) aviso "pedido novo sem repasse definido": o sistema desconta sozinho quando o repasse for definido (o texto mandava
--     descontar à mão e o desconto saía em dobro)
--  5) coluna para avisar uma vez quando o cliente novo sai depois da venda (a função asaas usa)
--  6) revisão de dados: pedido cancelado por revenda não é "sinal pago e pedido cancelado"
--  7) hora do passeio na agenda: só 00:00 a 23:59 (o check aceitava "25:00")
-- Idempotente.

alter table public.revendas add column if not exists comprador_saiu_em timestamptz;

create or replace function public._revenda_comprador(rid bigint)
 returns bigint
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select xb.id
    from public.revendas r
    join public.bloqueios xb on xb.lancha = r.lancha and xb.data = r.data and xb.revenda is null
    join public.anotacoes a on a.bloqueio_id = xb.id
   where r.id = rid
     and xb.criado_em <= r.ate
     and a.origem = 'buzios' and coalesce(a.sinal, 0) > 0
     and (xb.horario = r.horario or (xb.horario = 'dia' and r.horario in ('manha', 'tarde')))
     and not public._revenda_mesmo_cliente(r.credito_id, xb.id)
   order by xb.criado_em limit 1
$function$;
revoke execute on function public._revenda_comprador(bigint) from public, anon, authenticated;
grant execute on function public._revenda_comprador(bigint) to service_role;

create or replace function public._revenda_repasse_comprador()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare d numeric;
begin
  if new.repasse_dono is null or (old.repasse_dono is not null and new.repasse_dono <= old.repasse_dono) then return new; end if;
  select sum(repasse_desconto) into d from revendas where comprador_pedido = new.id and status = 'vendida' and repasse_desconto > 0;
  if d is null or exists (select 1 from repasses_pp where pedido = new.id) then return new; end if;
  new.repasse_dono := greatest(round(new.repasse_dono - d, 2), 0);
  return new;
end $function$;
revoke execute on function public._revenda_repasse_comprador() from public, anon, authenticated;

create or replace function public._revenda_trava_repasse()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare p public.pedidos;
begin
  if exists (select 1 from revendas where pedido_orig = new.pedido and status in ('ativa', 'vendida')) then
    raise exception 'REVENDA: pedido % foi para revenda, sem repasse ao dono', new.pedido using errcode = 'P0001';
  end if;
  select * into p from pedidos where id = new.pedido;
  if exists (select 1 from revendas r where r.status = 'ativa' and r.lancha = p.lancha and r.data = p.data
               and public._revenda_comprador(r.id) = p.bloqueio_id) then
    raise exception 'REVENDA: pedido % comprou uma data em revenda; o repasse espera a conferência', new.pedido using errcode = 'P0001';
  end if;
  return new;
end $function$;
revoke execute on function public._revenda_trava_repasse() from public, anon, authenticated;

-- 4 e 6: troca de trecho na função viva (create or replace mantém as permissões); se o trecho não existir e o novo também não, falha
do $$
declare d text; a text; b text;
begin
  d := pg_get_functiondef('public._revenda_conferir(bigint)'::regprocedure);
  a := 'está sem repasse definido: desconte %s'', ja, r.pedido_orig, pn.id, ja);';
  b := 'está sem repasse definido: quando for definido, o sistema desconta %s sozinho'', ja, r.pedido_orig, pn.id, ja);';
  if position(a in d) > 0 then execute replace(d, a, b);
  elsif position(b in d) = 0 then raise exception '_revenda_conferir: trecho não encontrado'; end if;

  d := pg_get_functiondef('public.revisao_dados()'::regprocedure);
  a := 'coalesce(p.motivo,'''') <> ''credito'' and coalesce(p.sinal_valor,0) > 10';
  b := 'coalesce(p.motivo,'''') not in (''credito'',''revenda'') and coalesce(p.sinal_valor,0) > 10';
  if position(a in d) > 0 then execute replace(d, a, b);
  elsif position(b in d) = 0 then raise exception 'revisao_dados: trecho não encontrado'; end if;
end $$;

-- 7: hora válida
alter table public.anotacoes drop constraint if exists anotacoes_hora_ini_check;
alter table public.anotacoes add constraint anotacoes_hora_ini_check check (hora_ini is null or hora_ini ~ '^([01][0-9]|2[0-3]):[0-5][0-9]$');
alter table public.anotacoes drop constraint if exists anotacoes_hora_fim_check;
alter table public.anotacoes add constraint anotacoes_hora_fim_check check (hora_fim is null or hora_fim ~ '^([01][0-9]|2[0-3]):[0-5][0-9]$');
