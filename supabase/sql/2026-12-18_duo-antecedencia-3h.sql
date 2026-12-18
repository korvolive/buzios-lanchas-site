-- publicar: auto
-- Rodrigo 18/12: o Thiago consegue entregar até 3 horas antes do início do passeio (a regra da madrugada continua: prazo antes das 9h fecha às 19h da véspera). Idempotente.
update public.mercados set antecedencia_h = 3, atualizado_em = now() where nome = 'Duo Market' and antecedencia_h <> 3;
