-- publicar: auto
-- 26/12: a revisão diária de 25/12 tirou de anon/authenticated o execute de _sinal_com e o vigia de permissões
-- alertou (risco de travar o link de pagamento). Devolvido na hora pelo conector; este arquivo deixa registrado.
-- Regra: nunca tirar permissão de função que já existe; pagamento nunca pode travar. Idempotente.
do $$ begin
  if to_regprocedure('public._sinal_com(numeric,numeric,numeric,numeric,numeric)') is not null then
    grant execute on function public._sinal_com(numeric,numeric,numeric,numeric,numeric) to anon, authenticated, service_role;
  end if;
end $$;
