-- publicar: auto
-- Revisão geral do código, segundo lote (2026-12-21). Idempotente; só create or replace (as permissões ficam como estão).
--
-- "Hoje" pelo relógio do banco (UTC) vira o dia às 21h de Brasília. Nestas funções isso fazia, entre 21h e meia-noite:
--   o cupom vencer 3 horas antes no último dia (pedido_cupom_antes, _melhor_cupom, meus_cupons*, cupom_do_cliente_operador);
--   dar para confirmar como "aconteceu" o passeio do dia seguinte (confirmar_passeio) e pagar indicação antes (pagar_indicacao);
--   o passeio de hoje sumir das listas do marinheiro e do ajudante e já contar como feito no perfil (passeios_marinheiro,
--   ajudante_dos_passeios_fixo, perfil_marinheiro);
--   validade do cupom de boas-vindas contada do dia seguinte (gerar_cupom_boas_vindas, resgatar_cupom_site);
--   consulta e liberação automática do próprio dia recusadas (criar_consulta, mb_libera_sinal_sozinho, _troca_ok, manut_sem_sobrepor).
-- A troca é só de current_date pelo dia de Brasília, no texto vivo de cada função.
do $$
declare
  r record; d text;
  sp constant text := '(now() at time zone ''America/Sao_Paulo'')::date';
begin
  for r in
    select p.oid from pg_proc p
     where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
       and p.proname in ('_melhor_cupom', '_troca_ok', 'ajudante_dos_passeios_fixo', 'confirmar_passeio', 'criar_consulta',
                         'cupom_do_cliente_operador', 'gerar_cupom_boas_vindas', 'mb_libera_sinal_sozinho', 'meus_cupons',
                         'meus_cupons_v2', 'meus_cupons_v3', 'pagar_indicacao', 'passeios_marinheiro', 'pedido_cupom_antes',
                         'perfil_marinheiro', 'resgatar_cupom_site', 'manut_sem_sobrepor')
  loop
    d := pg_get_functiondef(r.oid);
    if position('current_date' in d) = 0 then continue; end if; -- já aplicado
    execute replace(d, 'current_date', sp);
  end loop;
end $$;
