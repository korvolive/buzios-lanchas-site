-- publicar: auto
-- Preço dos jet skis da Búzios Jet Ski (Rodrigo 2026-12-23, combinado com o Joel): o mesmo o ano inteiro.
-- 30 min = R$ 400 e 1 h = R$ 750 (o que a empresa recebe; o cliente paga com a parte da Búzios Lanchas por cima).
-- Os outros tempos seguem a soma, sem passar do valor por minuto de 1 h (regra do sistema: tempo maior nunca mais caro por minuto):
-- 1h30 = 1.125, 2h = 1.500, 2h30 = 1.875, 3h = 2.250. Só a temporada baixa preenchida: média, alta e Réveillon usam a mesma tabela.
-- Idempotente: só troca a tabela dos jet skis que ainda não têm preço (não apaga o que o Joel ou o Rodrigo mudarem depois).
update public.jetskis
   set precos = '{"baixa:30":400,"baixa:60":750,"baixa:90":1125,"baixa:120":1500,"baixa:150":1875,"baixa:180":2250}'::jsonb,
       neto_hora = null, atualizado_em = now()
 where coalesce(precos, '{}'::jsonb) = '{}'::jsonb;
