-- publicar: auto
-- Kits de pesca (Rodrigo 2026-12-10). Idempotente, sem dado de cliente.
-- * Só o administrador liga "Lancha de pesca" em cada lancha (lanchas.dados->pesca->ligada).
-- * Com a pesca ligada, o dono escolhe no app quantos kits tem (1 até a lotação da lancha) e quanto recebe por kit (R$ 100 a R$ 200).
-- * O cliente escolhe de 0 até o número de pessoas do pedido (e até os kits da lancha). Preço do kit para o cliente = líquido do dono
--   + comissão da Búzios (mesma % da lancha, arredondada na dezena, como a taxa_buzios). Ex.: lancha nova 15%, R$ 150 -> R$ 170.
-- * Os kits são pagos inteiros online junto com o sinal (como jetski e fotógrafo): pedidos.pesca_valor entra no valor online e
--   pedidos.pesca_neto entra na parte do dono (repasse_dono), que sai no repasse normal dele. O sinal_valor continua só da lancha.

alter table public.pedidos add column if not exists pesca_kits integer;
alter table public.pedidos add column if not exists pesca_valor numeric;
alter table public.pedidos add column if not exists pesca_neto numeric;
alter table public.pedidos drop constraint if exists pedidos_pesca_kits_ck;
alter table public.pedidos add constraint pedidos_pesca_kits_ck check (pesca_kits is null or (pesca_kits >= 0 and pesca_kits <= 100));
alter table public.pedidos drop constraint if exists pedidos_pesca_valor_ck;
alter table public.pedidos add constraint pedidos_pesca_valor_ck check ((pesca_valor is null or pesca_valor >= 0) and (pesca_neto is null or pesca_neto >= 0));

-- configuração da pesca de uma lancha: ligada (admin), kits e líquido por kit (dono) e o preço do kit para o cliente
create or replace function public.pesca_cfg(l text, out ligada boolean, out kits integer, out neto numeric, out valor numeric)
language plpgsql stable security definer set search_path to 'public' as $$
declare d jsonb; pct numeric; tx numeric;
begin
  select dados->'pesca' into d from public.lanchas where slug = l and coalesce(dados->>'tipo', '') <> 'escuna';
  ligada := coalesce((d->>'ligada')::boolean, false);
  kits := case when ligada and coalesce(d->>'kits', '') ~ '^\d+$' then (d->>'kits')::int end;
  neto := case when ligada and coalesce(d->>'neto', '') ~ '^\d+(\.\d+)?$' then (d->>'neto')::numeric end;
  if not ligada or kits is null or kits <= 0 or neto is null or neto < 100 or neto > 200 or l = 'miss-bardot' then
    kits := null; neto := null; valor := null; return;
  end if;
  kits := least(kits, coalesce(public.lancha_capacidade(l), kits));
  select max(taxa_pct) into pct from public.precos_neto where lancha = l and taxa_pct is not null;
  tx := case when pct is not null then round(neto * pct / 100 / 10) * 10 else public.taxa_buzios(l, neto) end;
  valor := neto + coalesce(tx, 0);
end $$;
-- o líquido do dono não sai para o navegador: só as funções do banco usam (o site e o app leem pesca_site, sem o neto)
revoke all on function public.pesca_cfg(text) from public, anon, authenticated;

-- lanchas de pesca para o site: as que o administrador ligou; kits e preço do kit para o cliente quando o dono já definiu (senão nulos)
create or replace function public.pesca_site()
returns table(lancha text, kits integer, valor numeric)
language sql stable security definer set search_path to 'public' as $$
  select l.slug, c.kits, c.valor from public.lanchas l, lateral public.pesca_cfg(l.slug) c
   where coalesce((l.dados->'pesca'->>'ligada')::boolean, false) and l.slug <> 'miss-bardot' and coalesce(l.dados->>'tipo', '') <> 'escuna'
$$;
revoke all on function public.pesca_site() from public;
grant execute on function public.pesca_site() to anon, authenticated;

-- administrador liga ou desliga "Lancha de pesca"
create or replace function public.definir_pesca_lancha(s text, ligada boolean)
returns void language plpgsql security definer set search_path to 'public' as $$
begin
  if not public.e_admin() then raise exception 'so_admin'; end if;
  if s = 'miss-bardot' and ligada then raise exception 'Miss Bardot não permite pesca'; end if;
  update public.lanchas set dados = jsonb_set(coalesce(dados, '{}'::jsonb), '{pesca}',
         coalesce(dados->'pesca', '{}'::jsonb) || jsonb_build_object('ligada', coalesce(ligada, false)), true), atualizado_em = now()
   where slug = s and coalesce(dados->>'tipo', '') <> 'escuna';
  if not found then raise exception 'lancha'; end if;
end $$;
revoke all on function public.definir_pesca_lancha(text, boolean) from public, anon;
grant execute on function public.definir_pesca_lancha(text, boolean) to authenticated;

-- dono (ou administrador) diz quantos kits tem e quanto recebe por kit
create or replace function public.definir_pesca_kits(s text, p_kits integer, p_neto numeric)
returns void language plpgsql security definer set search_path to 'public' as $$
declare cap int;
begin
  if auth.uid() is null then raise exception 'login'; end if;
  if not (public.e_admin() or exists (select 1 from public.donos d where d.user_id = auth.uid() and d.lancha = s)) then raise exception 'so_dono_ou_admin'; end if;
  if not coalesce((select (dados->'pesca'->>'ligada')::boolean from public.lanchas where slug = s), false) then raise exception 'PESCA_DESLIGADA'; end if;
  cap := public.lancha_capacidade(s);
  if p_kits is null or p_kits < 1 or (cap is not null and p_kits > cap) then raise exception 'PESCA_KITS'; end if;
  if p_neto is null or p_neto < 100 or p_neto > 200 or p_neto <> round(p_neto) then raise exception 'PESCA_VALOR'; end if;
  update public.lanchas set dados = jsonb_set(dados, '{pesca}', (dados->'pesca') || jsonb_build_object('kits', p_kits, 'neto', p_neto), true), atualizado_em = now()
   where slug = s;
end $$;
revoke all on function public.definir_pesca_kits(text, integer, numeric) from public, anon;
grant execute on function public.definir_pesca_kits(text, integer, numeric) to authenticated;

-- pedido já pago (Pix com comprovante, Asaas ou PayPal)
create or replace function public._pesca_pago(p public.pedidos)
returns boolean language sql stable security definer set search_path to 'public' as $$
  select p.comprovante_em is not null or exists (select 1 from public.pagamentos_asaas a where a.pedido = p.id and a.pago_em is not null)
      or exists (select 1 from public.pagamentos_pp x where x.pedido = p.id and x.pago_em is not null)
$$;
revoke all on function public._pesca_pago(public.pedidos) from public, anon, authenticated;

-- confere e dá o valor dos kits do pedido (o que vem da tela é só a quantidade)
create or replace function public.tg_pedido_pesca()
returns trigger language plpgsql security definer set search_path to 'public' as $$
declare c record; k int; livre boolean := auth.uid() is null or public.e_admin() or coalesce(current_setting('app.pesca_ok', true), '') = '1';
begin
  if tg_op = 'UPDATE' then
    if (new.pesca_kits, new.pesca_valor, new.pesca_neto) is distinct from (old.pesca_kits, old.pesca_valor, old.pesca_neto) and not livre then
      new.pesca_kits := old.pesca_kits; new.pesca_valor := old.pesca_valor; new.pesca_neto := old.pesca_neto;
    end if;
    if (new.pesca_kits, new.lancha, new.pessoas) is not distinct from (old.pesca_kits, old.lancha, old.pessoas) then return new; end if;
  end if;
  k := coalesce(new.pesca_kits, 0);
  if k <= 0 then
    new.pesca_kits := null; new.pesca_valor := null; new.pesca_neto := null;
  else
    c := public.pesca_cfg(new.lancha);
    if c.kits is null then raise exception 'PESCA_INDISPONIVEL'; end if;
    if k > least(c.kits, coalesce(new.pessoas, k)) then
      -- grupo diminuiu depois do pedido: os kits acompanham; pedido novo com kits demais é recusado
      if tg_op = 'UPDATE' and new.pesca_kits is not distinct from old.pesca_kits then
        if public._pesca_pago(old) then return new; end if; -- já pago: os kits ficam como foram pagos (o administrador acerta)
        k := least(c.kits, coalesce(new.pessoas, k));
      else raise exception 'PESCA_KITS'; end if;
    end if;
    new.pesca_kits := k; new.pesca_neto := k * c.neto; new.pesca_valor := k * c.valor;
  end if;
  -- valor dos kits mudou: a parte do dono é refeita (zz_repasse_auto), nunca depois de pago
  if tg_op = 'UPDATE' and (new.pesca_valor, new.pesca_neto) is distinct from (old.pesca_valor, old.pesca_neto) then
    if public._pesca_pago(old) then
      raise exception 'PESCA_PAGO';
    end if;
    new.repasse_dono := null;
  end if;
  return new;
end $$;
revoke all on function public.tg_pedido_pesca() from public, anon, authenticated;
drop trigger if exists pedido_pesca on public.pedidos;
create trigger pedido_pesca before insert or update on public.pedidos
  for each row execute function public.tg_pedido_pesca();

-- Lucas (operador) ou administrador põe/tira kits num pedido ainda não pago
create or replace function public.pedido_pesca_kits(pid bigint, p_kits integer)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare p public.pedidos;
begin
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false)) then raise exception 'Sem acesso'; end if;
  select * into p from public.pedidos where id = pid for update;
  if p.id is null or p.status <> 'pendente' then return jsonb_build_object('ok', false, 'erro', 'status'); end if;
  perform set_config('app.pesca_ok', '1', true);
  update public.pedidos set pesca_kits = nullif(greatest(coalesce(p_kits, 0), 0), 0), atualizado_em = now() where id = pid
    returning * into p;
  perform set_config('app.pesca_ok', '', true);
  return jsonb_build_object('ok', true, 'kits', coalesce(p.pesca_kits, 0), 'valor', coalesce(p.pesca_valor, 0), 'neto', coalesce(p.pesca_neto, 0));
end $$;
revoke all on function public.pedido_pesca_kits(bigint, integer) from public, anon;
grant execute on function public.pedido_pesca_kits(bigint, integer) to authenticated;

-- o cliente manda só a quantidade; valor e líquido o banco calcula
grant insert (pesca_kits) on public.pedidos to authenticated;

-- grupo: cada lancha leva os kits dela no valor online
drop function if exists public.pedido_grupo(bigint);
create function public.pedido_grupo(pid bigint)
 returns table(id bigint, principal boolean, lancha text, status text, sinal_valor numeric, jetski_valor numeric, repasse_dono numeric, bloqueio_id bigint,
   pagar_ate timestamp with time zone, horario text, hora_ini text, hora_fim text, jetski_min integer, jetski_cortesia integer, jetski_ini text,
   preco_base numeric, preco_cliente numeric, pessoas integer, fotografo_valor numeric, pesca_valor numeric)
 language sql stable security definer set search_path to 'public'
as $function$
  with me as (select a.grupo from public.pedidos p join public.anotacoes a on a.bloqueio_id = p.bloqueio_id where p.id = pid),
  pr as (select min(a.bloqueio_id) b from public.anotacoes a, me where me.grupo is not null and a.grupo = me.grupo),
  m as (select p.*, (p.bloqueio_id = pr.b) eh from public.pedidos p join public.anotacoes a on a.bloqueio_id = p.bloqueio_id, me, pr
         where me.grupo is not null and a.grupo = me.grupo and p.status in ('pendente', 'aprovado'))
  select m.id, m.eh, m.lancha, m.status, m.sinal_valor, m.jetski_valor, m.repasse_dono, m.bloqueio_id, m.pagar_ate, m.horario, m.hora_ini, m.hora_fim,
         m.jetski_min::int, m.jetski_cortesia::int, m.jetski_ini::text, m.preco_base, m.preco_cliente, m.pessoas, m.fotografo_valor, m.pesca_valor
    from m order by m.eh desc, m.bloqueio_id
$function$;
revoke all on function public.pedido_grupo(bigint) from public, anon, authenticated;

-- valor online e mensagens do sinal com os kits; parte do dono com o líquido dos kits
do $do$
declare fn text; f text; g text;
begin
  foreach fn in array array['public.valor_online', 'public._convite_pagar', 'public.ativar_conta_cliente', 'public.conversao_paypal',
                            'public.dono_aprovar', 'public.liberar_sinal', 'public.mb_libera_sinal_sozinho',
                            'public.alterar_pedido', 'public.trocar_horario_pedido', 'public.tg_repasse_auto'] loop
    begin
      f := pg_get_functiondef(fn::regproc);
    exception when others then raise exception 'pesca: função % não encontrada (%)', fn, sqlerrm;
    end;
    if position('pesca_' in f) > 0 then continue; end if;
    g := f;
    -- o texto "com o fotógrafo" continua olhando só o fotógrafo
    g := replace(g, 'coalesce(p.fotografo_valor, 0) > 0', '@@FP@@');
    g := replace(g, 'coalesce(new.fotografo_valor, 0) > 0', '@@FN@@');
    g := replace(g, 'coalesce(p.fotografo_valor,0)', 'coalesce(p.fotografo_valor,0) + coalesce(p.pesca_valor,0)');
    g := replace(g, 'coalesce(p.fotografo_valor, 0)', 'coalesce(p.fotografo_valor, 0) + coalesce(p.pesca_valor, 0)');
    g := replace(g, 'coalesce(pd.fotografo_valor, 0)', 'coalesce(pd.fotografo_valor, 0) + coalesce(pd.pesca_valor, 0)');
    g := replace(g, 'coalesce(new.fotografo_valor, 0)', 'coalesce(new.fotografo_valor, 0) + coalesce(new.pesca_valor, 0)');
    g := replace(g, 'coalesce(fotografo_valor, 0) into ok, jn', 'coalesce(fotografo_valor, 0) + coalesce(pesca_valor, 0) into ok, jn');
    g := replace(g, 'jetski_valor, fotografo_valor into pd', 'jetski_valor, fotografo_valor, pesca_valor into pd');
    g := replace(g, 'fotografo_valor, cliente into pd', 'fotografo_valor, pesca_valor, cliente into pd');
    g := replace(g, 'then new.repasse_dono := r; end if;', 'then new.repasse_dono := r + coalesce(new.pesca_neto, 0); end if; -- kits de pesca (2026-12-10): líquido inteiro do dono');
    g := replace(replace(g, '@@FP@@', 'coalesce(p.fotografo_valor, 0) > 0'), '@@FN@@', 'coalesce(new.fotografo_valor, 0) > 0');
    if g = f then raise exception 'pesca: nada para trocar em %', fn; end if;
    execute g;
  end loop;
end $do$;

-- Seafari (Rodrigo 2026-12-10): primeira lancha de pesca, 5 kits a R$ 150 líquido por kit. Só grava se ainda não tiver configuração
-- (depois disso quem muda é o administrador e o dono pelo app).
update public.lanchas set dados = jsonb_set(coalesce(dados, '{}'::jsonb), '{pesca}', '{"ligada": true, "kits": 5, "neto": 150}'::jsonb, true), atualizado_em = now()
 where slug = 'seafari' and (dados->'pesca') is null;
