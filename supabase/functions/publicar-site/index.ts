// Búzios Lanchas: publica o site na hora em que uma lancha muda no painel (Rodrigo 2026-12-08).
// Chamada só pelo pg_cron (job "publicar-site", a cada minuto, com x-chave de resgate_config) quando site_publicacao
// está pendente (trigger em lanchas, precos, fotos, lanchas_ia). Dispara o workflow deploy.yml do GitHub no modo "auto":
// o workflow confere se o banco mudou em relação ao site e só então gera as páginas e envia para a HostGator (~20 min).
// Segredo: GITHUB_PUBLICAR_TOKEN (token fine-grained só deste repositório, permissão Actions: Read and write).
// Sem o segredo ou com erro do GitHub: nada é publicado, fica registrado em site_publicacao.ultimo_status e tenta de novo
// mais tarde (sem segredo: a cada 1 h; erro: a cada 3 min). A verificação agendada do GitHub continua como rede de segurança.
import { createClient } from "npm:@supabase/supabase-js@2.45.4";

const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { "content-type": "application/json" } });
const REPO = "korvolive/buzios-lanchas-site";

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ erro: "metodo" }, 405);
  const { data: cfg } = await db.from("resgate_config").select("chave").eq("id", 1).maybeSingle();
  if (!cfg?.chave || req.headers.get("x-chave") !== cfg.chave) return json({ erro: "nao" }, 401);

  const inicio = new Date();
  const { data: st } = await db.from("site_publicacao").select("pendente_desde").eq("id", 1).maybeSingle();
  if (!st?.pendente_desde) return json({ ok: true, nada: true });

  const token = Deno.env.get("GITHUB_PUBLICAR_TOKEN");
  if (!token) {
    await db.from("site_publicacao").update({ ultimo_disparo: new Date(Date.now() + 3600_000).toISOString(), ultimo_status: "sem GITHUB_PUBLICAR_TOKEN" }).eq("id", 1);
    return json({ ok: false, erro: "sem token" });
  }

  let code = 0, expira: string | null = null;
  try {
    const r = await fetch(`https://api.github.com/repos/${REPO}/actions/workflows/deploy.yml/dispatches`, {
      method: "POST",
      headers: { authorization: `Bearer ${token}`, accept: "application/vnd.github+json", "x-github-api-version": "2022-11-28", "user-agent": "buzios-publicar-site" },
      body: JSON.stringify({ ref: "main", inputs: { auto: "true" } }),
      signal: AbortSignal.timeout(15000),
    });
    code = r.status;
    expira = r.headers.get("github-authentication-token-expiration");
    await r.body?.cancel();
  } catch (_) { code = 0; }

  if (code === 204) {
    // mudança que chegou depois do início deste disparo continua pendente (o próximo envio pega)
    const { data: atual } = await db.from("site_publicacao").select("ultima_mudanca").eq("id", 1).maybeSingle();
    const depois = atual?.ultima_mudanca && new Date(atual.ultima_mudanca) > inicio;
    await db.from("site_publicacao").update({
      pendente_desde: depois ? atual!.ultima_mudanca : null,
      ultimo_disparo: inicio.toISOString(), ultimo_status: "disparado", token_expira: expira,
    }).eq("id", 1);
    return json({ ok: true, disparado: true });
  }
  await db.from("site_publicacao").update({ ultimo_disparo: inicio.toISOString(), ultimo_status: `erro GitHub ${code}` }).eq("id", 1);
  return json({ ok: false, erro: code }, 502);
});
