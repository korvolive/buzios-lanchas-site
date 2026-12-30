// Gestão Náutica de Búzios (protótipo para a Prefeitura, 29/12/2026): "sala de demonstração" compartilhada entre aparelhos.
// O que um aparelho manda (mensagem do chat náutico, alerta/SOS, "vou ajudar") aparece nos outros em poucos segundos,
// para mostrar ao secretário um SOS saindo de um celular e chegando no painel da Prefeitura e nas lanchas mais próximas.
// Só dados de exemplo: nenhum cliente, nenhum pagamento, nada do Búzios Lanchas.
//   GET  ?desde=<id>  -> { eventos: [...], ultimo }   (últimas 24 h, a partir do último "zerar")
//   POST { uid, tipo, autor, papel, lancha, texto, lat, lon, ref, extra } -> { ok, id }
// Segurança: tabela sem acesso direto (RLS sem política); aqui tudo é validado e cortado no tamanho; no máximo 30 envios
// por minuto por IP (o IP fica guardado só como hash); eventos com mais de 3 dias são apagados.
import { createClient } from "npm:@supabase/supabase-js@2.45.4";

const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
const CORS = { "access-control-allow-origin": "*", "access-control-allow-headers": "authorization, apikey, content-type, x-client-info", "access-control-allow-methods": "GET, POST, OPTIONS" };
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...CORS, "content-type": "application/json", "cache-control": "no-store" } });

const TIPOS = new Set(["chat", "alerta", "sos", "sos_fim", "ajuda", "apagar", "fixar", "suspender", "zerar", "denuncia", "ocorrencia", "resolver", "cargo"]);
const COLS = "id,criado,uid,tipo,autor,papel,lancha,texto,lat,lon,ref,extra";
const txt = (v: unknown, n: number) => (typeof v === "string" ? v.replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f]/g, "").trim().slice(0, n) : null) || null;
// posição só vale na região de Búzios (o resto é descartado)
const num = (v: unknown, a: number, b: number) => (typeof v === "number" && Number.isFinite(v) && v >= a && v <= b ? +v.toFixed(6) : null);

async function hashIp(req: Request) {
  const ip = (req.headers.get("x-forwarded-for") || "").split(",")[0].trim() || "?";
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode("nautica-demo:" + ip));
  return [...new Uint8Array(d)].slice(0, 12).map(b => b.toString(16).padStart(2, "0")).join("");
}

Deno.serve(async req => {
  if (req.method === "OPTIONS") return new Response(null, { headers: CORS });
  try {
    if (req.method === "GET") {
      const desde = Math.max(0, parseInt(new URL(req.url).searchParams.get("desde") || "0", 10) || 0);
      const dia = new Date(Date.now() - 24 * 3600e3).toISOString();
      const { data: z } = await db.from("nautica_demo_eventos").select("id").eq("tipo", "zerar").gte("criado", dia).order("id", { ascending: false }).limit(1);
      const corte = Math.max(desde, z?.[0]?.id ? z[0].id - 1 : 0);
      const { data, error } = await db.from("nautica_demo_eventos").select(COLS).gt("id", corte).gte("criado", dia).order("id").limit(300);
      if (error) throw error;
      return json({ eventos: data || [], ultimo: data?.length ? data[data.length - 1].id : desde, zerado: z?.[0]?.id || null });
    }
    if (req.method !== "POST") return json({ erro: "metodo" }, 405);
    const len = +(req.headers.get("content-length") || 0);
    if (len > 4000) return json({ erro: "grande" }, 413);
    const raw = await req.text();
    if (raw.length > 4000) return json({ erro: "grande" }, 413);
    const b = JSON.parse(raw || "{}");
    const uid = typeof b.uid === "string" && /^[a-z0-9-]{8,40}$/i.test(b.uid) ? b.uid : null;
    const tipo = typeof b.tipo === "string" && TIPOS.has(b.tipo) ? b.tipo : null;
    if (!uid || !tipo) return json({ erro: "dados" }, 400);
    let extra: unknown = null;
    if (b.extra && typeof b.extra === "object") { const s = JSON.stringify(b.extra); if (s.length <= 1500) extra = JSON.parse(s); }
    const ip_hash = await hashIp(req);
    const umMin = new Date(Date.now() - 60e3).toISOString();
    const { count } = await db.from("nautica_demo_eventos").select("id", { count: "exact", head: true }).eq("ip_hash", ip_hash).gte("criado", umMin);
    if ((count || 0) >= 30) return json({ erro: "devagar" }, 429);
    const linha = {
      uid, tipo, extra, ip_hash,
      autor: txt(b.autor, 60), papel: txt(b.papel, 40), lancha: txt(b.lancha, 40), texto: txt(b.texto, 500), ref: txt(b.ref, 40),
      lat: num(b.lat, -23.2, -22.3), lon: num(b.lon, -42.4, -41.5),
    };
    const { data, error } = await db.from("nautica_demo_eventos").upsert(linha, { onConflict: "uid", ignoreDuplicates: true }).select("id").maybeSingle();
    if (error) throw error;
    // limpeza: nada fica mais de 3 dias
    if (Math.random() < 0.2) await db.from("nautica_demo_eventos").delete().lt("criado", new Date(Date.now() - 3 * 864e5).toISOString());
    return json({ ok: true, id: data?.id || null });
  } catch (e) {
    console.error("nautica-demo", (e as Error)?.message || e);
    return json({ erro: "falhou" }, 500);
  }
});
