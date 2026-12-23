-- publicar: auto
-- Revisão de segurança 23/12/2026.
-- 1) salvar_fotos: o enquadramento (p) de cada foto só no formato esperado ("center 50%", "30% 40%"). Antes o dono podia gravar
--    qualquer texto ali, e o painel montava a capa da lancha com esse texto (risco de script na tela do administrador).
-- 2) limpa_pedido_cliente: pedido criado pelo cliente não traz prazo de pagamento nem marcas de aviso prontas (só o servidor grava).
-- Idempotente; create or replace mantém as permissões das funções.
do $$
declare d text; n text;
begin
  d := pg_get_functiondef('public.salvar_fotos(text,jsonb)'::regprocedure);
  if position('enquadramento_invalido' in d) = 0 then
    n := replace(d, $a$if jsonb_array_length(nova)>15 then raise exception 'limite_15'; end if;$a$,
      $b$if jsonb_array_length(nova)>15 then raise exception 'limite_15'; end if;
  if exists (select 1 from jsonb_array_elements(nova) x where jsonb_typeof(x) <> 'object'
             or (x ? 'p' and jsonb_typeof(x->'p') <> 'null' and (jsonb_typeof(x->'p') <> 'string' or (x->>'p') !~ '^[a-z0-9% .]{1,30}$'))) then
    raise exception 'enquadramento_invalido';
  end if;$b$);
    if n = d then raise exception 'salvar_fotos: trecho não encontrado'; end if;
    execute n;
  end if;

  d := pg_get_functiondef('public.limpa_pedido_cliente()'::regprocedure);
  if position('new.pagar_ate := null' in d) = 0 then
    n := replace(d, $a$new.data_pedida := null; new.cliente_trocas := 0;$a$,
      $b$new.pagar_ate := null; new.wa_pix_em := null; new.wa_aprovado_dono_em := null; new.wa_aprovado_cliente_em := null;
  new.data_pedida := null; new.cliente_trocas := 0;$b$);
    if n = d then raise exception 'limpa_pedido_cliente: trecho não encontrado'; end if;
    execute n;
  end if;
end $$;
