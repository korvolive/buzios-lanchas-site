-- publicar: auto
-- Barman com dois valores (Rodrigo 21/12): a empresa define o do passeio de 4 horas e o de 7 horas (diária completa).
-- * barmans.diaria = 7 horas (já existia); barmans.diaria_4h = 4 horas. O de 7 horas é sempre igual ou maior.
-- * diaria_4h vazio = a empresa não atende passeio de 4 horas.
-- * Trocar o horário de um pedido ainda não pago refaz o valor do barman. Idempotente.

alter table public.barmans add column if not exists diaria_4h numeric;
alter table public.barmans drop constraint if exists barmans_diaria_4h_check;
alter table public.barmans add constraint barmans_diaria_4h_check check (diaria_4h is null or (diaria_4h between 150 and 2000 and diaria is not null and diaria_4h <= diaria));

-- líquido da empresa pelo horário (null = não atende). Administrador: sem valor de 4 horas, vale o de 7
create or replace function public.barman_preco(b public.barmans, p_horario text, p_adm boolean default false)
returns numeric language sql immutable set search_path to 'public' as $$
  select case when p_horario in ('manha', 'tarde') then coalesce(b.diaria_4h, case when p_adm then b.diaria end) else b.diaria end
$$;
revoke all on function public.barman_preco(public.barmans, text, boolean) from public, anon, authenticated;

create or replace function public._barman_troca2(fn text, de text, para text)
returns void language plpgsql set search_path to 'public' as $$
declare d text := pg_get_functiondef(fn::regprocedure);
begin
  if position(para in d) > 0 then return; end if;
  if position(de in d) = 0 then raise exception 'barman 4h/7h: trecho não achado em %: %', fn, left(de, 80); end if;
  execute replace(d, de, para);
end $$;
revoke all on function public._barman_troca2(text, text, text) from public, anon, authenticated;

do $do$ begin
  -- pedido: valor pelo horário
  perform public._barman_troca2('public.tg_pedido_barman()',
    'new.barman_neto := b.diaria + ni; new.barman_valor := public.barman_valor(b.diaria, b.comissao_pct) + vi;',
    'new.barman_neto := public.barman_preco(b, new.horario, adm) + ni; new.barman_valor := public.barman_valor(public.barman_preco(b, new.horario, adm), b.comissao_pct) + vi;');
  perform public._barman_troca2('public.tg_pedido_barman()',
    'if b.user_id = new.cliente then raise exception ''BARMAN_INDISPONIVEL''; end if;',
    'if b.user_id = new.cliente then raise exception ''BARMAN_INDISPONIVEL''; end if;
  if public.barman_preco(b, new.horario, adm) is null then raise exception ''BARMAN_SO_DIA''; end if; -- não atende 4 horas');
  perform public._barman_troca2('public.tg_pedido_barman()',
    'return new; -- valor combinado fica',
    '-- mudou entre 4 e 7 horas antes de pagar: refaz o valor do barman (os itens ficam como estavam)
      if new.barman is not null and new.status = ''pendente'' and old.status = ''pendente'' and new.barman_repasse is null
         and (new.horario = ''dia'') is distinct from (old.horario = ''dia'') then
        select * into b from public.barmans where id = new.barman;
        if public.barman_preco(b, new.horario, adm) is null then raise exception ''BARMAN_SO_DIA''; end if;
        select coalesce(sum((x->>''qtd'')::numeric * (x->>''neto'')::numeric), 0), coalesce(sum((x->>''qtd'')::numeric * (x->>''valor'')::numeric), 0)
          into ni, vi from jsonb_array_elements(coalesce(new.barman_itens, ''[]''::jsonb)) x;
        new.barman_neto := public.barman_preco(b, new.horario, adm) + ni;
        new.barman_valor := public.barman_valor(public.barman_preco(b, new.horario, adm), coalesce(new.barman_pct, b.comissao_pct)) + vi;
      end if;
      return new; -- fora isso, valor combinado fica');
  -- troca de horário na página de pagamento: a empresa não atende o novo horário
  perform public._barman_troca2('public.trocar_horario_pedido(bigint,text)',
    'if sqlerrm like ''JETSKI_%'' then',
    'if sqlerrm like ''BARMAN_%'' then return jsonb_build_object(''erro'', ''horario''); end if;
    if sqlerrm like ''JETSKI_%'' then');
  -- site
  perform public._barman_troca2('public.barmans_site(date,text)',
    '''valor'', public.barman_valor(b.diaria, b.comissao_pct),',
    '''valor'', public.barman_valor(b.diaria, b.comissao_pct), ''valor4'', public.barman_valor(b.diaria_4h, b.comissao_pct),');
  -- perfil da empresa
  perform public._barman_troca2('public.barman_salvar(jsonb)',
    'if p ? ''vagas'' then',
    'if p ? ''diaria_4h'' then
    d := nullif(p->>''diaria_4h'', '''')::numeric;
    if d is not null and (d < 150 or d > 2000) then raise exception ''DIARIA''; end if;
    v.diaria_4h := round(d);
  end if;
  if v.diaria_4h is not null and (v.diaria is null or v.diaria_4h > v.diaria) then raise exception ''VALOR_4H_MAIOR''; end if;
  if p ? ''vagas'' then');
  perform public._barman_troca2('public.barman_salvar(jsonb)', 'diaria = v.diaria, vagas', 'diaria = v.diaria, diaria_4h = v.diaria_4h, vagas');
end $do$;
drop function if exists public._barman_troca2(text, text, text);
revoke all on function public.tg_pedido_barman() from public, anon, authenticated;

-- lista do administrador com os dois valores
drop function if exists public.barmans_admin();
create function public.barmans_admin()
returns table (id uuid, user_id uuid, nome text, foto text, diaria numeric, comissao_pct int, valor numeric, vagas int, ativo boolean, oculto boolean,
               conta_ok boolean, proximos int, equipe int, itens int, diaria_4h numeric, valor_4h numeric)
language sql stable security definer set search_path to 'public' as $$
  select b.id, b.user_id, b.nome, b.foto, b.diaria, b.comissao_pct, public.barman_valor(b.diaria, b.comissao_pct), b.vagas, b.ativo, b.oculto,
         exists (select 1 from public.asaas_contas c where c.user_id = b.user_id and c.aprovada_em is not null),
         (select count(*)::int from public.barman_dias d where d.barman = b.id and d.tipo = 'passeio' and d.removido_em is null
            and d.data >= (now() at time zone 'America/Sao_Paulo')::date),
         (select count(*)::int from public.barman_equipe e where e.barman = b.id and e.ativo),
         (select count(*)::int from public.barman_bebidas i where i.barman = b.id and i.ativo),
         b.diaria_4h, public.barman_valor(b.diaria_4h, b.comissao_pct)
  from public.barmans b where public.e_admin() order by b.ativo desc, b.nome
$$;
revoke all on function public.barmans_admin() from public, anon;
grant execute on function public.barmans_admin() to authenticated;
notify pgrst, 'reload schema';
