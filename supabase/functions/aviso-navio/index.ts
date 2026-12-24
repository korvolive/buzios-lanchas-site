// Búzios Lanchas: aviso ao administrador quando uma reserva de Búzios está marcada para embarcar num píer que vai ter navio de
// cruzeiro no mesmo dia (Rodrigo 2026-12-24: navio no Porto Veleiro, não dá para embarcar no Porto Veleiro; navio no Píer do
// Centro, idem; o Píer do Golfinho nunca recebe navio). Escala em public.navios_escala; fila public.avisos_navio, gerada pelo
// cron aviso-navio (15 em 15 min, avisos_navio_gerar), arquivo supabase/sql/2026-12-24_navios-escala-aviso.sql.
// Só administradores: push (app e iPhone) e e-mail, um aviso juntando tudo o que entrou na fila. Nada vai ao cliente nem ao dono,
// e a reserva não muda sozinha. Sem emoji.
// POST {acao:"enviar"} com x-chave (resgate_config.chave). POST {acao:"ver"} com x-chave: devolve os textos dos conflitos atuais
// sem mandar nada (teste).
import webpush from "npm:web-push@3.6.7";
import { createClient } from "npm:@supabase/supabase-js@2.45.4";

const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { "content-type": "application/json" } });
const SITE = "https://www.lanchaembuzios.com.br";

// ---------- push (web e iPhone) ----------
let vapid = false;
let apnsJwt: { t: string; em: number } | null = null;
async function apnsToken() {
  if (apnsJwt && Date.now() - apnsJwt.em < 50 * 60e3) return apnsJwt.t;
  const pem = (Deno.env.get("APNS_KEY_P8") || "").replace(/-----[A-Z ]+-----/g, "").replace(/\s+/g, "");
  const key = await crypto.subtle.importKey("pkcs8", Uint8Array.from(atob(pem), (c) => c.charCodeAt(0)), { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const b64u = (b: Uint8Array) => btoa(String.fromCharCode(...b)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  const enc = (o: unknown) => b64u(new TextEncoder().encode(JSON.stringify(o)));
  const head = `${enc({ alg: "ES256", kid: Deno.env.get("APNS_KEY_ID") })}.${enc({ iss: Deno.env.get("APNS_TEAM_ID"), iat: Math.floor(Date.now() / 1000) })}`;
  const sig = new Uint8Array(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(head)));
  apnsJwt = { t: `${head}.${b64u(sig)}`, em: Date.now() };
  return apnsJwt.t;
}
async function push(subs: any[], msg: (l: string) => { title: string; body: string }, tag: string) {
  if (!subs.length) return 0;
  if (!vapid) {
    const { data: k } = await db.from("push_config").select("publica, privada").eq("id", 1).maybeSingle();
    if (!k) return 0;
    webpush.setVapidDetails(SITE, k.publica, k.privada); vapid = true;
  }
  let n = 0;
  await Promise.all(subs.map(async (s) => {
    const m = msg(["pt", "en", "es"].includes(s.lang) ? s.lang : "pt");
    try {
      if (String(s.endpoint).startsWith("apns:")) {
        const r = await fetch(`https://api.push.apple.com/3/device/${s.endpoint.slice(5)}`, {
          method: "POST",
          headers: { authorization: `bearer ${await apnsToken()}`, "apns-topic": "br.com.lanchaembuzios.app", "apns-push-type": "alert", "apns-priority": "10", "apns-collapse-id": tag.slice(0, 64) },
          body: JSON.stringify({ aps: { alert: m, sound: "default" }, url: "/login/" }),
        });
        if (!r.ok) { const t = await r.text(); throw Object.assign(new Error(t), { statusCode: /BadDeviceToken|Unregistered|DeviceTokenNotForTopic/.test(t) ? 410 : r.status }); }
      } else {
        await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, JSON.stringify({ ...m, url: "/login/", tag }), { TTL: 86400, urgency: "high" });
      }
      n++;
    } catch (e: any) { if (e?.statusCode === 404 || e?.statusCode === 410) await db.from("push_subs").delete().eq("endpoint", s.endpoint); }
  }));
  return n;
}

async function emailAdmins(m: { texto: string; linhas: string[]; assunto: string }) {
  const { data: ads } = await db.from("admins").select("user_id");
  let n = 0;
  for (const a of ads || []) {
    const u = (await db.auth.admin.getUserById(a.user_id)).data?.user;
    if (!u?.email || !u.email_confirmed_at || /@sem-email\.lanchaembuzios\.com\.br$/.test(u.email)) continue;
    const meta = { ...(u.user_metadata || {}) };
    const pr = String(meta.nome || meta.full_name || "").trim().split(" ")[0];
    const msg = { lang: "pt", oi: pr ? `Olá, ${pr}!` : "Olá!", texto: m.texto, linhas: m.linhas, nota: "Píer do Golfinho nunca recebe navio. A reserva não foi mudada: troque o local no painel se precisar.", botao: "Abrir o painel" };
    await db.auth.admin.updateUserById(u.id, { user_metadata: { ...meta, msg, assunto: m.assunto } });
    const { error } = await db.auth.signInWithOtp({ email: u.email, options: { shouldCreateUser: false, emailRedirectTo: `${SITE}/login/` } });
    await db.auth.admin.updateUserById(u.id, { user_metadata: { ...meta, msg: null, assunto: null } });
    if (error) console.error("email", error.message); else n++;
  }
  return n;
}

// ---------- textos ----------
const SEM = ["dom", "seg", "ter", "qua", "qui", "sex", "sáb"];
const dia = (d: string) => { const [y, m, dd] = d.split("-"); return `${SEM[new Date(`${d}T12:00:00Z`).getUTCDay()]} ${dd}/${m}/${y}`; };
const diaCurto = (d: string) => d.slice(8, 10) + "/" + d.slice(5, 7);
const h = (t: string) => { const [hh, mm] = String(t || "").split(":"); return mm && mm !== "00" ? `${Number(hh)}h${mm}` : `${Number(hh)}h`; };
const nv = (n: string) => String(n || "").split(/\s+/).map((w) => /^(MSC|SH)$/.test(w) ? w : w.charAt(0) + w.slice(1).toLowerCase()).join(" ");
const PIER: Record<string, string> = { centro: "Píer do Centro", porto_veleiro: "Porto Veleiro" };
const PERIODO: Record<string, string> = { manha: "manhã", tarde: "tarde", dia: "dia inteiro", noite: "noite" };
function passeio(c: any) {
  const p = c.hora_ini && c.hora_fim ? `${h(c.hora_ini)} às ${h(c.hora_fim)}` : (PERIODO[c.horario] || c.horario || "");
  return `${c.lancha_nome}${p ? ` ${p}` : ""}${c.cliente ? ` (${String(c.cliente).trim()})` : ""}`;
}
function linha(c: any) {
  return `${dia(c.data)}: ${passeio(c)} embarca no ${PIER[c.pier]}, e o ${nv(c.navio)} fica lá das ${h(c.chegada)} às ${h(c.partida)}. Livre: ${c.livre}.`;
}
function montar(cs: any[]) {
  const um = cs.length === 1 ? cs[0] : null;
  const push = um
    ? { title: `Navio no ${PIER[um.pier]} dia ${diaCurto(um.data)}`, body: `${passeio(um)} embarca no ${PIER[um.pier]}. ${nv(um.navio)} lá das ${h(um.chegada)} às ${h(um.partida)}. Livre: ${um.livre}.` }
    : { title: `${cs.length} reservas em píer com navio`, body: cs.slice(0, 4).map((c) => `${diaCurto(c.data)} ${c.lancha_nome} no ${PIER[c.pier]}`).join("; ") + (cs.length > 4 ? ` e mais ${cs.length - 4}` : "") + ". Detalhes no e-mail." };
  const texto = um ? "Uma reserva está marcada para embarcar num píer que vai ter navio no mesmo dia." : `${cs.length} reservas estão marcadas para embarcar num píer que vai ter navio no mesmo dia.`;
  const assunto = um ? `Navio no ${PIER[um.pier]} dia ${diaCurto(um.data)}: ${um.lancha_nome}` : `${cs.length} reservas em píer com navio`;
  return { push, texto, linhas: cs.map(linha), assunto };
}

const chave = (c: any) => `${c.bloqueio_id}|${c.data}|${c.pier}|${c.navio}`;
async function conflitos() {
  const { data, error } = await db.rpc("_navio_conflitos");
  if (error) throw new Error(error.message);
  return ((data || []) as any[]).sort((x, y) => String(x.data).localeCompare(String(y.data)));
}

async function enviar() {
  const { data: fila } = await db.from("avisos_navio").select("id").is("enviado_em", null).lt("tentativas", 5)
    .gt("criado_em", new Date(Date.now() - 2 * 864e5).toISOString()).order("id").limit(30);
  if (!fila?.length) return { enviados: 0 };
  // pega os avisos para si antes de mandar: pg_net e cron ao mesmo tempo não mandam duas vezes
  const { data: meus } = await db.from("avisos_navio").update({ enviado_em: new Date().toISOString() })
    .in("id", fila.map((f: any) => f.id)).is("enviado_em", null).select("*");
  if (!meus?.length) return { enviados: 0 };
  try {
    // confere de novo na hora: se o local ou a data já mudou, não avisa
    const atuais = new Map((await conflitos()).map((c) => [chave(c), c]));
    const vale = meus.filter((a: any) => atuais.has(chave(a)));
    const resolvidos = meus.filter((a: any) => !atuais.has(chave(a)));
    for (const a of resolvidos) await db.from("avisos_navio").update({ resultado: { ja_resolvido: true }, tentativas: a.tentativas + 1 }).eq("id", a.id);
    if (!vale.length) return { enviados: 0, ja_resolvidos: resolvidos.length };
    const cs = vale.map((a: any) => atuais.get(chave(a))).sort((x: any, y: any) => String(x.data).localeCompare(String(y.data)));
    const m = montar(cs);
    const { data: adm } = await db.from("admins").select("user_id");
    const { data: subs } = await db.from("push_subs").select("endpoint, p256dh, auth, lang").in("user_id", (adm || []).map((x: any) => x.user_id));
    const res = { push: await push(subs || [], () => m.push, `navio-${vale[0].id}`), email: await emailAdmins(m), avisos: vale.length };
    for (const a of vale) await db.from("avisos_navio").update({ resultado: res, tentativas: a.tentativas + 1 }).eq("id", a.id);
    return { enviados: vale.length, ja_resolvidos: resolvidos.length, ...res };
  } catch (e) {
    console.error("aviso-navio", e);
    for (const a of meus) await db.from("avisos_navio").update({ enviado_em: null, tentativas: a.tentativas + 1, resultado: { erro: String(e).slice(0, 200) } }).eq("id", a.id);
    return { enviados: 0, erro: true };
  }
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ erro: "metodo" }, 405);
  const ch = req.headers.get("x-chave") || "";
  const cfg = ch ? (await db.from("resgate_config").select("chave").eq("id", 1).maybeSingle()).data : null;
  if (!(cfg?.chave && ch === cfg.chave)) return json({ erro: "chave" }, 403);
  const b = await req.json().catch(() => ({}));
  try {
    if (b.acao === "enviar") return json(await enviar());
    if (b.acao === "ver") { const cs = await conflitos(); return json({ total: cs.length, ...(cs.length ? montar(cs) : {}) }); }
    return json({ erro: "acao" }, 400);
  } catch (e) {
    console.error(e);
    return json({ erro: "falhou" }, 500);
  }
});
