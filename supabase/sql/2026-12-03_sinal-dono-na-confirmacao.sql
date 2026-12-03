-- publicar: auto
-- Rodrigo 2026-12-03: a confirmação do passeio que vai para o dono da lancha diz, curto, quanto do sinal é dele e quando fica
-- disponível no app. Pix: já disponível (ou ainda hoje, quando sai pelo saldo no cron de 10 min). Cartão brasileiro: próximo dia
-- útil (antecipação automática do Asaas ligada). Cartão não antecipável (estrangeiro): a data que o Asaas informa. PayPal: quando o
-- PayPal liberar. Dono sem conta aprovada no Asaas: fica no saldo até a conta ser aprovada. Sem sinal pago e Miss Bardot: nada.
-- 1) pagamentos_asaas.antecipavel: o "anticipable" do Asaas, gravado pela função asaas ao conferir o crédito.
-- 2) _dono_libera_cartao(pedido): dia em que o cartão do pedido cai (null se não é cartão ou já caiu).
-- 3) sinal_dono_info(pedido): o painel (admin) e a VPS (operador) leem só o que a mensagem precisa; nunca a comissão.
-- 4) meu_saldo_v2: no app do dono, "cai dia" do cartão passa a ser essa data (antes mostrava o dia do pagamento).
-- Idempotente.
alter table public.pagamentos_asaas add column if not exists antecipavel boolean;

create or replace function public._dono_libera_cartao(p_pedido bigint)
 returns date
 language plpgsql stable security definer
 set search_path to 'public'
as $function$
declare
  v_cartao boolean; v_caiu boolean; v_nao_antecipa boolean; v_previsto date; v_pago_em date; v_data date;
begin
  select bool_or(a.metodo = 'cartao'),
         bool_and(a.metodo <> 'cartao' or a.credito_em is not null or coalesce(a.antecipada, false)
                  or a.status in ('RECEIVED', 'RECEIVED_IN_CASH')),
         bool_or(a.metodo = 'cartao' and a.antecipavel = false),
         max(a.credito_previsto) filter (where a.metodo = 'cartao'),
         (min(a.pago_em) at time zone 'America/Sao_Paulo')::date
    into v_cartao, v_caiu, v_nao_antecipa, v_previsto, v_pago_em
    from pagamentos_asaas a
   where a.pedido = p_pedido and a.pago_em is not null and coalesce(a.status, '') !~ 'REFUND|CHARGEBACK';
  if not coalesce(v_cartao, false) or coalesce(v_caiu, false) then return null; end if;
  if coalesce(v_nao_antecipa, false) and v_previsto is not null then
    return v_previsto; -- cartão sem antecipação (estrangeiro): a data do próprio Asaas
  end if;
  v_data := v_pago_em + 1; -- antecipação automática do Asaas: próximo dia útil
  while extract(isodow from v_data) in (6, 7) loop v_data := v_data + 1; end loop;
  return v_data;
end;
$function$;
revoke all on function public._dono_libera_cartao(bigint) from public, anon, authenticated;

create or replace function public.sinal_dono_info(p_pedido bigint)
 returns jsonb
 language plpgsql stable security definer
 set search_path to 'public'
as $function$
declare
  p record;
  hoje date := (now() at time zone 'America/Sao_Paulo')::date;
  v_asaas boolean; v_cartao boolean; v_split boolean; v_pp boolean; v_conta boolean; v_data date; v_estr boolean;
begin
  if not (public.e_admin() or coalesce(public.papel_painel() = 'operador', false)) then raise exception 'Sem permissão'; end if;
  select id, lancha, repasse_dono into p from pedidos where id = p_pedido and status = 'aprovado';
  if p.id is null or p.lancha = 'miss-bardot' or coalesce(p.repasse_dono, 0) <= 0 then
    return jsonb_build_object('estado', 'nada');
  end if;
  select bool_or(true), bool_or(a.metodo = 'cartao'), bool_or(a.wallet_id is not null and coalesce(a.repasse, 0) > 0),
         bool_or(a.metodo = 'cartao' and a.antecipavel = false)
    into v_asaas, v_cartao, v_split, v_estr
    from pagamentos_asaas a
   where a.pedido = p.id and a.pago_em is not null and coalesce(a.status, '') !~ 'REFUND|CHARGEBACK';
  v_pp := exists (select 1 from pagamentos_pp g where g.pedido = p.id and g.pago_em is not null and g.captura is not null);
  if not coalesce(v_asaas, false) and not v_pp then
    return jsonb_build_object('estado', 'nada'); -- sem sinal pago online (cobrar no embarque, comprovante): não fala de sinal
  end if;
  if exists (select 1 from repasses_pp r where r.pedido = p.id and coalesce(r.comprovante, '') not like '%enviando%') then
    return jsonb_build_object('estado', 'ja', 'valor', p.repasse_dono);
  end if;
  -- sem divisão do Asaas, a parte do dono só sai para conta aprovada; sem ela fica no saldo dele
  v_conta := exists (select 1 from donos d join asaas_contas c on c.user_id = d.user_id
                      where d.lancha = p.lancha and c.aprovada_em is not null and c.wallet_id is not null);
  if not coalesce(v_split, false) and not v_conta then
    return jsonb_build_object('estado', 'sem_conta', 'valor', p.repasse_dono);
  end if;
  if not coalesce(v_asaas, false) then
    return jsonb_build_object('estado', 'paypal', 'valor', p.repasse_dono);
  end if;
  v_data := public._dono_libera_cartao(p.id);
  if v_data is null then
    -- Pix (ou cartão que já caiu): com divisão o Asaas já mandou; sem divisão a função asaas transfere na próxima passada
    return jsonb_build_object('estado', case when coalesce(v_split, false) then 'ja' else 'hoje' end, 'valor', p.repasse_dono);
  end if;
  if v_data <= hoje then
    return jsonb_build_object('estado', 'hoje', 'valor', p.repasse_dono); -- dia previsto chegou e ainda não caiu
  end if;
  return jsonb_build_object('estado', 'data', 'valor', p.repasse_dono, 'data', v_data, 'estrangeiro', coalesce(v_estr, false));
end;
$function$;
revoke all on function public.sinal_dono_info(bigint) from public, anon;
grant execute on function public.sinal_dono_info(bigint) to authenticated;

-- app do dono: o "cai dia" do cartão passa a ser o dia em que o cartão cai, não o dia do pagamento
do $do$
declare f text;
begin
  f := pg_get_functiondef('public.meu_saldo_v2()'::regprocedure);
  if position('dono.libera <= hoje.d, dono.libera' in f) > 0 then
    f := replace(f, 'dono.libera <= hoje.d, dono.libera',
      'coalesce(public._dono_libera_cartao(dono.id), dono.libera) <= hoje.d, coalesce(public._dono_libera_cartao(dono.id), dono.libera)');
    execute f;
  end if;
end $do$;
