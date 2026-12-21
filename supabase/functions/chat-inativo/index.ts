// Búzios Lanchas: chat inativo (Rodrigo, 2026-10-22). Chamada a cada 15 min pelo pg_cron (job "chat-inativo").
// O banco (inativar_chats) marca os chats sem mensagem há 6 h, com a última palavra de quem atende, e grava no chat
// a mensagem de sistema 'inativo'. Aqui só avisa o cliente no celular. Sem login: repetir a chamada não faz nada novo.
import webpush from "npm:web-push@3.6.7";
import { createClient } from "npm:@supabase/supabase-js@2.45.4";

// iPhone (app da loja): aparelhos "apns:<token>" vão direto para a Apple (chave .p8 nos segredos APNS_*). Antes só notificar e
// aviso-aprovacao mandavam; nas outras funções o envio falhava calado e o iPhone ficava sem aviso (revisão geral 2026-11-16).
{
  const wp = webpush.sendNotification.bind(webpush);
  let jwt: { t: string; em: number } | null = null;
  const tok = async () => {
    if (jwt && Date.now() - jwt.em < 50 * 60e3) return jwt.t;
    const pem = (Deno.env.get("APNS_KEY_P8") || "").replace(/-----[A-Z ]+-----/g, "").replace(/\s+/g, "");
    const key = await crypto.subtle.importKey("pkcs8", Uint8Array.from(atob(pem), (c) => c.charCodeAt(0)), { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
    const b64u = (b: Uint8Array) => btoa(String.fromCharCode(...b)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
    const enc = (o: unknown) => b64u(new TextEncoder().encode(JSON.stringify(o)));
    const head = `${enc({ alg: "ES256", kid: Deno.env.get("APNS_KEY_ID") })}.${enc({ iss: Deno.env.get("APNS_TEAM_ID"), iat: Math.floor(Date.now() / 1000) })}`;
    const sig = new Uint8Array(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(head)));
    jwt = { t: `${head}.${b64u(sig)}`, em: Date.now() };
    return jwt.t;
  };
  // deno-lint-ignore no-explicit-any
  (webpush as any).sendNotification = async (s: any, payload?: any, o?: any) => {
    if (!String(s?.endpoint || "").startsWith("apns:")) return wp(s, payload, o);
    let m: any = {}; try { m = typeof payload === "string" ? JSON.parse(payload) : (payload || {}); } catch (_) { m = { body: String(payload || "") }; }
    const r = await fetch(`https://api.push.apple.com/3/device/${String(s.endpoint).slice(5)}`, {
      method: "POST",
      headers: { authorization: `bearer ${await tok()}`, "apns-topic": "br.com.lanchaembuzios.app", "apns-push-type": "alert", "apns-priority": "10", ...(m.tag ? { "apns-collapse-id": String(m.tag).slice(0, 64) } : {}) },
      body: JSON.stringify({ aps: { alert: { title: m.title || "Búzios Lanchas", body: m.body || "" }, sound: "default" }, url: m.url || "/" }),
    });
    if (r.ok) return { statusCode: r.status };
    const t = await r.text();
    // aparelho que saiu do app: 410 para quem chamou apagar a inscrição, como no Web Push
    throw Object.assign(new Error(t), { statusCode: /BadDeviceToken|Unregistered|DeviceTokenNotForTopic/.test(t) ? 410 : r.status, body: t });
  };
}

const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
const T: Record<string, { title: string; body: string }> = {
  pt: { title: "Atendimento inativo", body: "Seu chat com a Búzios Lanchas ficou inativo. É só mandar qualquer mensagem que a gente continua de onde parou." },
  en: { title: "Chat inactive", body: "Your Búzios Lanchas chat is now inactive. Just send any message and we'll pick up where we left off." },
  es: { title: "Atención inactiva", body: "Tu chat con Búzios Lanchas quedó inactivo. Solo envía cualquier mensaje y seguimos donde lo dejamos." },
};
const lang = (x: string) => (["pt", "en", "es"].includes(x) ? x : "pt");

Deno.serve(async req => {
  try {
    // só o agendamento (pg_cron com a chave interna) roda a limpeza e os avisos (revisão 22/11)
    const chave = req.headers.get("x-chave") || "";
    const cfgK = chave ? (await db.from("resgate_config").select("chave").eq("id", 1).maybeSingle()).data : null;
    if (!(cfgK?.chave && chave === cfgK.chave)) return new Response(JSON.stringify({ erro: "chave" }), { status: 403, headers: { "content-type": "application/json" } });
    const { data: rows, error } = await db.rpc("inativar_chats");
    if (error) throw error;
    if (!rows?.length) return new Response(JSON.stringify({ chats: 0 }), { headers: { "content-type": "application/json" } });
    const { data: k } = await db.from("push_config").select("publica, privada").eq("id", 1).maybeSingle();
    let enviados = 0;
    const hBR = new Date(Date.now() - 3 * 3600 * 1000).getUTCHours(); // de madrugada (23h às 7h) o chat fica inativo sem apitar no celular do cliente (revisão 2026-12-21)
    if (k && hBR >= 7 && hBR < 23) {
      webpush.setVapidDetails("mailto:korvolive@gmail.com", k.publica, k.privada);
      const { data: subs } = await db.from("push_subs").select("endpoint, p256dh, auth, lang, user_id").in("user_id", rows.map((r: any) => r.cliente));
      await Promise.all((subs || []).map(async (s: any) => {
        const r: any = rows.find((x: any) => x.cliente === s.user_id);
        try {
          await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } },
            JSON.stringify({ ...T[lang(s.lang)], url: `/login/?chat=${r.cid}`, tag: `chat-${r.cid}` }), { TTL: 86400 });
          enviados++;
        } catch (e: any) {
          if (e?.statusCode === 404 || e?.statusCode === 410) await db.from("push_subs").delete().eq("endpoint", s.endpoint);
        }
      }));
    }
    return new Response(JSON.stringify({ chats: rows.length, enviados }), { headers: { "content-type": "application/json" } });
  } catch (e) {
    console.error(e);
    return new Response(JSON.stringify({ erro: "falhou" }), { status: 500 });
  }
});
