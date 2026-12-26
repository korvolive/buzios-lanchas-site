#!/usr/bin/env bash
# Limpa o cache da Cloudflare depois de cada envio (2026-12-26): o site passou a ir pela Cloudflare para abrir mais rápido.
# Sem isso, uma página publicada poderia continuar velha na Cloudflare (o plano grátis guarda por no mínimo 2 horas).
# Chave CF_PURGE_TOKEN = só permissão "Cache Purge" na zona lanchaembuzios.com.br. Sem a chave, avisa e não falha o envio.
set -u
ZONA="28c91ea9692d47780d199b43d7aff256" # lanchaembuzios.com.br (id público da zona, não é segredo)
if [ -z "${CF_PURGE_TOKEN:-}" ]; then
  echo "::warning::CF_PURGE_TOKEN não configurado: cache da Cloudflare não foi limpo"
  exit 0
fi
for t in 1 2 3; do
  r=$(curl -sS --max-time 30 -X POST "https://api.cloudflare.com/client/v4/zones/$ZONA/purge_cache" \
    -H "Authorization: Bearer $CF_PURGE_TOKEN" -H "Content-Type: application/json" \
    --data '{"purge_everything":true}')
  if echo "$r" | grep -q '"success": *true'; then echo "cache da Cloudflare limpo"; exit 0; fi
  echo "tentativa $t falhou: $(echo "$r" | head -c 300)"; sleep 10
done
echo "::error::não consegui limpar o cache da Cloudflare"
exit 1
