// deno test supabase/functions/asaas/regra-revenda.test.ts
import { assertEquals } from "jsr:@std/assert@1";
import { decidirEstornoRevenda } from "./regra-revenda.ts";
const base = { pedido: 10, pagos: [{ valor: 2150 }], grupo: false, paypal: false, auto: true };
Deno.test("pago pelo Asaas: segue para o estorno automático", () => assertEquals(decidirEstornoRevenda(base), null));
Deno.test("sem pedido (lançado no painel): à mão", () => assertEquals(decidirEstornoRevenda({ ...base, pedido: null })?.estorno, "manual:sem_pedido"));
Deno.test("Pix direto para o Rodrigo: à mão", () => assertEquals(decidirEstornoRevenda({ ...base, pagos: [] })?.estorno, "manual:pago_por_fora"));
Deno.test("PayPal: à mão", () => assertEquals(decidirEstornoRevenda({ ...base, pagos: [], paypal: true })?.estorno, "manual:paypal"));
Deno.test("duas cobranças: à mão", () => assertEquals(decidirEstornoRevenda({ ...base, pagos: [{ valor: 1 }, { valor: 2 }] })?.estorno, "manual:varios_pagamentos"));
Deno.test("grupo: à mão com o valor", () => assertEquals(decidirEstornoRevenda({ ...base, grupo: true }), { estorno: "manual:grupo", valor: 2150 }));
Deno.test("estorno automático desligado: simulação", () => assertEquals(decidirEstornoRevenda({ ...base, auto: false }), { estorno: "manual:simulado", valor: 2150 }));
Deno.test("Asaas + PayPal: à mão", () => assertEquals(decidirEstornoRevenda({ ...base, paypal: true })?.estorno, "manual:varios_pagamentos"));
Deno.test("parte por fora (crédito maior que o sinal do Asaas): à mão com o crédito", () => assertEquals(decidirEstornoRevenda({ ...base, pagos: [{ valor: 1100, sinal: 1000 }], credito: 2150 }), { estorno: "manual:parte_por_fora", valor: 2150 }));
Deno.test("crédito igual ao sinal: automático", () => assertEquals(decidirEstornoRevenda({ ...base, pagos: [{ valor: 2200, sinal: 2150 }], credito: 2150 }), null));
