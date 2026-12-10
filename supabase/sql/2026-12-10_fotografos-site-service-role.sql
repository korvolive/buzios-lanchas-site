-- publicar: auto
-- Revisão diária 10/12: a página de pagamento (edge paypal-checkout, chave service_role) chamava fotografos_site
-- e levava "permission denied" (12 vezes em 24 h), então o bloco de fotógrafo nunca aparecia no /pagar/.
-- Idempotente: só acrescenta o EXECUTE que faltava.
grant execute on function public.fotografos_site(date) to service_role;
