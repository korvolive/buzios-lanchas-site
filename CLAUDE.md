# Segurança

Antes de qualquer mudança, leia e siga `SEGURANCA.md` (regras de desenvolvimento seguro assumidas com o Asaas).

# Mapa do projeto (Graphify)

Este repositório tem um mapa pronto do código em `graphify-out/` (graph.json, GRAPH_REPORT.md, graph.html).

- Antes de sair abrindo muitos arquivos, leia `graphify-out/GRAPH_REPORT.md` e consulte o mapa:
  `graphify query "<pergunta>"`, `graphify explain "<nome>"`, `graphify affected "<nome>"`.
- Se o comando `graphify` não existir na sessão, instale com `pip install "graphifyy[sql]"`.
- Depois de mudar código, atualize o mapa (é rápido e não gasta token) e inclua no mesmo commit:
  `graphify update . && graphify cluster-only . --no-label`
- Rede de segurança: o workflow `.github/workflows/mapa-graphify.yml` atualiza o mapa sozinho a cada push no `main` (se alguém esquecer).
- Conflito em `graphify-out/` (ex.: o robô atualizou o main antes do seu PR): NUNCA grave marcas `<<<<<<<`. Pegue a versão do main (`git checkout origin/main -- graphify-out`) e rode o update de novo. O workflow conserta sozinho um mapa estragado, mas evite.
- Limite: o código JavaScript dentro dos arquivos `.html` (index.html, login/index.html etc.) não entra no mapa. Para essas páginas, use busca normal.
- `graphify-out/` e `CLAUDE.md` não vão para o site (excluídos no deploy).

# Publicar no Supabase sem confirmação

O workflow `.github/workflows/supabase-publicar.yml` publica sozinho no push para o `main`:
- funções alteradas em `supabase/functions/<nome>/` (verify_jwt vem de `supabase/config.toml`; função nova precisa entrar lá);
- arquivos SQL novos em `supabase/sql/` que tenham a linha `-- publicar: auto` (escreva SQL idempotente).
Assim edge e SQL saem pelo PR, sem depender do conector Supabase nem de frase do Rodrigo. Precisa do segredo `SUPABASE_ACCESS_TOKEN` no GitHub.

# Permissão das funções do banco

Ao recriar uma função (`drop function` + `create function` + `revoke ... from public, anon, authenticated`), devolva a permissão do servidor: `grant execute on function public.<nome>(<args>) to service_role;`. Sem isso a edge function quebra (caso 10/12/2026: `pedido_grupo` recriada no SQL de kits de pesca derrubou todas as páginas /pagar). O workflow `.github/workflows/permissoes-supabase.yml` confere de hora em hora e depois de cada SQL publicado, e devolve sozinho a permissão das funções que as edge chamam.

# Fotos para o Storage

Fotos que o Rodrigo manda (ex.: jet skis) ficam em `supabase/storage/lanchas/jetski-<uuid>/` e sobem sozinhas no push para o `main` pelo workflow `.github/workflows/fotos-storage.yml` (só bucket `lanchas`, pastas `jetski-<uuid>`). O SQL com `-- publicar: auto` grava as URLs públicas no banco.
