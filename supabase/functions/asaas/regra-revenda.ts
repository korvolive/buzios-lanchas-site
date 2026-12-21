// Revenda da data (Rodrigo 21/12/2026): decide se o estorno do primeiro cliente sai sozinho pelo Asaas ou fica para o Rodrigo
// devolver à mão. Arquivo separado para dar para testar sem subir a função (regra-revenda.test.ts).
export type RevEst = { estorno: string; valor?: number };
export function decidirEstornoRevenda(x: { pedido: number | null; pagos: { valor: number; sinal?: number; asaas_real?: string | null }[]; grupo: boolean; paypal: boolean; auto: boolean; credito?: number | null }): RevEst | null {
  if (!x.pedido) return { estorno: "manual:sem_pedido" };
  if (!x.pagos.length) return { estorno: x.paypal ? "manual:paypal" : "manual:pago_por_fora" };
  if (x.pagos.length > 1 || x.paypal) return { estorno: "manual:varios_pagamentos" }; // Asaas + PayPal: devolver só uma parte não serve
  // parte do sinal paga por fora do Asaas (o crédito é maior que o sinal desta cobrança): à mão, com o valor do crédito
  if (x.credito != null && +x.pagos[0].sinal! > 0 && x.credito > +x.pagos[0].sinal! + 0.01) return { estorno: "manual:parte_por_fora", valor: x.credito };
  if (x.grupo) return { estorno: "manual:grupo", valor: +x.pagos[0].valor };
  if (!x.auto) return { estorno: "manual:simulado", valor: +x.pagos[0].valor };
  return null; // segue para o estorno no Asaas
}
