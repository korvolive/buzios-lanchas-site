-- publicar: auto
-- Revisão diária 17/12: pedido com barman não pode virar passeio de 4 h nem ganhar gente além da lotação
-- (antes o trigger só conferia quando o barman ou os itens mudavam; trocar_horario_pedido passava direto).
-- Administrador continua livre, como no resto do barman. Só create or replace: as permissões ficam como estão.
create or replace function public.tg_pedido_barman()
returns trigger language plpgsql security definer set search_path to 'public' as $$
declare b public.barmans; cap int; tela boolean := auth.uid() is not null and not public.e_admin(); adm boolean := public.e_admin();
  it jsonb; bb public.barman_bebidas; q int; vi numeric := 0; ni numeric := 0; itens jsonb := '[]'::jsonb; vistos bigint[] := '{}';
begin
  if tg_op = 'UPDATE' then
    if tela and (new.barman, new.barman_itens, new.barman_valor, new.barman_neto, new.barman_pct, new.barman_repasse, new.barman_repasse_em)
        is distinct from (old.barman, old.barman_itens, old.barman_valor, old.barman_neto, old.barman_pct, old.barman_repasse, old.barman_repasse_em)
        and coalesce(current_setting('app.barman_ok', true), '') <> '1' then
      new.barman := old.barman; new.barman_itens := old.barman_itens; new.barman_valor := old.barman_valor; new.barman_neto := old.barman_neto;
      new.barman_pct := old.barman_pct; new.barman_repasse := old.barman_repasse; new.barman_repasse_em := old.barman_repasse_em;
    end if;
    if (new.barman, new.barman_itens) is not distinct from (old.barman, old.barman_itens) then
      -- barman continua: trocar para 4 h ou pôr mais gente (sem lugar para ele) não passa (revisão 17/12)
      if new.barman is not null and not adm and (new.horario, new.pessoas) is distinct from (old.horario, old.pessoas) then
        if coalesce(new.horario, '') <> 'dia' then raise exception 'BARMAN_SO_DIA'; end if;
        cap := public.lancha_capacidade(new.lancha);
        if coalesce(new.pessoas, 0) > coalesce(old.pessoas, 0) and cap is not null
           and coalesce(new.pessoas, 0) + 1 + (case when new.fotografo is not null then 1 else 0 end) > cap then raise exception 'BARMAN_LOTACAO'; end if;
      end if;
      return new; -- valor combinado fica
    end if;
    if old.barman_repasse is not null then raise exception 'BARMAN_PAGO'; end if;
  else
    new.barman_repasse := null; new.barman_repasse_em := null;
  end if;
  if new.barman is null then
    new.barman_itens := null; new.barman_valor := null; new.barman_neto := null; new.barman_pct := null; return new;
  end if;
  select * into b from public.barmans where id = new.barman;
  if b.id is null or not b.ativo or b.diaria is null or (b.oculto and not adm and auth.uid() is not null) then raise exception 'BARMAN_INDISPONIVEL'; end if;
  if b.user_id = new.cliente then raise exception 'BARMAN_INDISPONIVEL'; end if;
  if not adm then
    if coalesce(new.horario, '') <> 'dia' then raise exception 'BARMAN_SO_DIA'; end if;
    if public.barman_tarde(new.data, new.horario, new.hora_ini::text) then raise exception 'BARMAN_TARDE'; end if;
  end if;
  -- ocupa um lugar (o fotógrafo, se tiver, ocupa outro)
  cap := public.lancha_capacidade(new.lancha);
  if cap is not null and coalesce(new.pessoas, 0) + 1 + (case when new.fotografo is not null then 1 else 0 end) > cap then raise exception 'BARMAN_LOTACAO'; end if;
  if public.barman_livre(new.barman, new.data, new.id) is null then raise exception 'BARMAN_OCUPADO'; end if;
  -- itens do cardápio: só da empresa escolhida, ativos, 1 a 20 de cada, sem repetir
  if new.barman_itens is not null and jsonb_typeof(new.barman_itens) <> 'array' then raise exception 'BARMAN_ITENS'; end if;
  if jsonb_array_length(coalesce(new.barman_itens, '[]'::jsonb)) > 30 then raise exception 'BARMAN_ITENS'; end if;
  for it in select x from jsonb_array_elements(coalesce(new.barman_itens, '[]'::jsonb)) x loop
    if jsonb_typeof(it) <> 'object' or coalesce(it->>'id', '') !~ '^\d{1,12}$' or coalesce(it->>'qtd', '') !~ '^\d{1,3}$' then raise exception 'BARMAN_ITENS'; end if;
    q := (it->>'qtd')::int;
    if q < 1 or q > 20 or ((it->>'id')::bigint = any(vistos)) then raise exception 'BARMAN_ITENS'; end if;
    select * into bb from public.barman_bebidas where id = (it->>'id')::bigint and barman = b.id and ativo;
    if bb.id is null then raise exception 'BARMAN_ITENS'; end if;
    vistos := vistos || bb.id;
    itens := itens || jsonb_build_array(jsonb_build_object('id', bb.id, 'nome', bb.nome, 'detalhe', bb.detalhe, 'qtd', q,
                                                           'neto', bb.neto, 'valor', public.barman_valor(bb.neto, b.comissao_pct)));
    ni := ni + q * bb.neto; vi := vi + q * public.barman_valor(bb.neto, b.comissao_pct);
  end loop;
  new.barman_itens := itens; new.barman_pct := b.comissao_pct;
  new.barman_neto := b.diaria + ni; new.barman_valor := public.barman_valor(b.diaria, b.comissao_pct) + vi;
  return new;
end $$;
revoke all on function public.tg_pedido_barman() from public, anon, authenticated;
