// Búzios Lanchas: aviso ao administrador quando um cliente conclui o cadastro pelo QR code/link de um parceiro ou vendedor
// (Rodrigo 2026-12-05: "pessoa tal concluiu um cadastro através do parceiro tal, horário tal", para ver se a parceria rende).
// Fila public.avisos_cadastro_vendedor (trigger em cliente_vendedor, arquivo 2026-12-05_aviso-cadastro-parceiro.sql).
// Administradores: push (app e iPhone) e e-mail. Vendedor/parceiro do link (Rodrigo 2026-12-23): push no idioma do aparelho, só com
// o primeiro nome do cliente; o sininho do app e o WhatsApp (só dentro da janela de 24 h, pela VPS) leem a mesma fila. Nada vai ao cliente. Sem emoji.
// POST {acao:"enviar"} com x-chave (resgate_config.chave): pg_net na hora e cron de 15 em 15 min se sobrou aviso.
// POST {acao:"ver", id} ou {acao:"ver", cliente, vendedor} com x-chave: devolve os textos sem mandar nada (teste).
// POST {acao:"leitura", id} com x-chave (Rodrigo 2026-12-27): push aos administradores a cada leitura do QR/link (linha 'abriu' de
// vendedor_funil, trigger em 2026-12-27_aviso-leitura-qr-vendedor.sql). {acao:"leitura", id, ver:true} devolve o texto sem mandar.
import webpush from "npm:web-push@3.6.7";
import { createClient } from "npm:@supabase/supabase-js@2.45.4";

const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { "content-type": "application/json" } });
const SITE = "https://www.lanchaembuzios.com.br";
const quando = (iso: string, comHora = true) => new Date(iso).toLocaleString("pt-BR", { timeZone: "America/Sao_Paulo", day: "2-digit", month: "2-digit", ...(comHora ? { hour: "2-digit", minute: "2-digit" } : { year: "numeric" }) }).replace(",", " às");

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

// quem é o vendedor: nome da empresa primeiro (igual ao painel e aos avisos de sinal pago), depois pessoa, depois código
async function vendedorTxt(uid: string) {
  const { data: v } = await db.from("vendedores").select("codigo, empresa").eq("user_id", uid).maybeSingle();
  const pf = (await db.from("perfis").select("nome").eq("user_id", uid).maybeSingle()).data?.nome;
  const cl = (await db.from("clientes").select("nome").eq("user_id", uid).maybeSingle()).data?.nome;
  const nome = String(v?.empresa || "").trim() || String(pf || "").trim() || String(cl || "").trim() || String(v?.codigo || "");
  const dono = !!(await db.from("donos").select("user_id").eq("user_id", uid).limit(1).maybeSingle()).data;
  const tipo = dono ? "dono de lancha" : "vendedor"; // parceiros e vendedores viraram um grupo só (Rodrigo 2026-12-06)
  return { txt: `${tipo} ${nome}`.trim(), codigo: v?.codigo || "" };
}
async function montar(a: any) {
  const { data: c } = await db.from("clientes").select("nome, criado_em").eq("user_id", a.cliente).maybeSingle();
  const cli = String(c?.nome || (await db.from("perfis").select("nome").eq("user_id", a.cliente).maybeSingle()).data?.nome || "Cliente sem nome").trim();
  const v = await vendedorTxt(a.vendedor);
  const nova = !c?.criado_em || Date.parse(a.criado_em) - Date.parse(c.criado_em) < 6 * 3600e3;
  const hora = quando(a.criado_em);
  const push = { title: `Cadastro pelo ${v.txt}`, body: nova ? `${cli} criou a conta em ${hora}.` : `${cli} entrou pelo link em ${hora} (já tinha conta desde ${quando(c!.criado_em, false)}).` };
  const linhas = [`Cliente: ${cli}`, `Pelo: ${v.txt}${v.codigo ? ` (código ${v.codigo})` : ""}`, `Horário: ${hora}`,
    nova ? "Conta criada agora" : `Já tinha conta desde ${quando(c!.criado_em, false)}; agora ficou ligado a este vendedor`];
  const assunto = `Cadastro novo: ${cli} · ${v.txt}`;
  return { push, linhas, assunto, cli, v: v.txt };
}

// aviso ao próprio vendedor/parceiro: só o primeiro nome do cliente
const VEND: Record<string, (c: string, nova: boolean) => { title: string; body: string }> = {
  pt: (c, nova) => ({ title: "Cadastro pelo seu link", body: nova ? `${c} concluiu o cadastro pelo seu link e agora é seu cliente.` : `${c} entrou pelo seu link e agora é seu cliente.` }),
  en: (c, nova) => ({ title: "Sign-up through your link", body: nova ? `${c} completed sign-up through your link and is now your client.` : `${c} came in through your link and is now your client.` }),
  es: (c, nova) => ({ title: "Registro por tu enlace", body: nova ? `${c} completó el registro por tu enlace y ahora es tu cliente.` : `${c} entró por tu enlace y ahora es tu cliente.` }),
};
async function montarVend(a: any) {
  const { data: c } = await db.from("clientes").select("nome, criado_em").eq("user_id", a.cliente).maybeSingle();
  const nome = String(c?.nome || (await db.from("perfis").select("nome").eq("user_id", a.cliente).maybeSingle()).data?.nome || "").trim();
  const primeiro = nome.split(/\s+/)[0] || "Cliente";
  const nova = !c?.criado_em || Date.parse(a.criado_em) - Date.parse(c.criado_em) < 6 * 3600e3;
  return { primeiro, nova, msg: (l: string) => (VEND[l] || VEND.pt)(primeiro, nova) };
}

async function emailAdmins(m: any) {
  const { data: ads } = await db.from("admins").select("user_id");
  let n = 0;
  for (const a of ads || []) {
    const u = (await db.auth.admin.getUserById(a.user_id)).data?.user;
    if (!u?.email || !u.email_confirmed_at || /@sem-email\.lanchaembuzios\.com\.br$/.test(u.email)) continue;
    const meta = { ...(u.user_metadata || {}) };
    const pr = String(meta.nome || meta.full_name || "").trim().split(" ")[0];
    const msg = { lang: "pt", oi: pr ? `Olá, ${pr}!` : "Olá!", texto: `Cadastro novo pelo ${m.v}.`, linhas: m.linhas, nota: "O cliente fica ligado a esse vendedor por 2 anos.", botao: "Abrir o painel" };
    await db.auth.admin.updateUserById(u.id, { user_metadata: { ...meta, msg, assunto: m.assunto } });
    const { error } = await db.auth.signInWithOtp({ email: u.email, options: { shouldCreateUser: false, emailRedirectTo: `${SITE}/login/` } });
    await db.auth.admin.updateUserById(u.id, { user_metadata: { ...meta, msg: null, assunto: null } });
    if (error) console.error("email", error.message); else n++;
  }
  return n;
}

async function enviar() {
  const { data: fila } = await db.from("avisos_cadastro_vendedor").select("id").is("enviado_em", null).lt("tentativas", 5)
    .gt("criado_em", new Date(Date.now() - 2 * 864e5).toISOString()).order("id").limit(20);
  if (!fila?.length) return { enviados: 0 };
  const { data: adm } = await db.from("admins").select("user_id");
  const { data: subs } = await db.from("push_subs").select("endpoint, p256dh, auth, lang").in("user_id", (adm || []).map((x: any) => x.user_id));
  const out: any[] = [];
  for (const f of fila) {
    // pega o aviso para si antes de mandar: pg_net e cron ao mesmo tempo não mandam duas vezes
    const { data: a } = await db.from("avisos_cadastro_vendedor").update({ enviado_em: new Date().toISOString() }).eq("id", f.id).is("enviado_em", null).select("*").maybeSingle();
    if (!a) continue;
    const ja: any = a.resultado || {};
    const res: any = { ...ja };
    delete res.erro;
    try {
      const m = await montar(a);
      if (ja.push === undefined) res.push = await push(subs || [], () => m.push, `cad-vend-${a.id}`);
      if (!(ja.email > 0)) res.email = await emailAdmins(m);
      const upd: any = { resultado: res, tentativas: a.tentativas + 1 };
      if (a.vend_push == null) { // vendedor/parceiro: uma vez por aviso, nos aparelhos dele
        const vm = await montarVend(a);
        const { data: vs } = await db.from("push_subs").select("endpoint, p256dh, auth, lang").eq("user_id", a.vendedor);
        upd.vend_push = await push(vs || [], vm.msg, `cad-vend-v-${a.id}`);
        res.vend_push = upd.vend_push;
      }
      await db.from("avisos_cadastro_vendedor").update(upd).eq("id", a.id);
    } catch (e) {
      console.error("aviso", a.id, e);
      await db.from("avisos_cadastro_vendedor").update({ enviado_em: null, tentativas: a.tentativas + 1, resultado: { ...res, erro: String(e).slice(0, 200) } }).eq("id", a.id);
      res.erro = true;
    }
    out.push({ id: a.id, ...res });
  }
  return { enviados: out.length, avisos: out };
}

// leitura do QR/link: uma vez por linha (aviso_em marcado antes de mandar), só leitura recente
async function montarLeitura(f: any) {
  const { data: v } = await db.from("vendedores").select("user_id").eq("codigo", f.vendedor).maybeSingle();
  const vt = v?.user_id ? await vendedorTxt(v.user_id) : { txt: `vendedor ${f.vendedor}`, codigo: f.vendedor };
  const meia = `${new Date(f.criado_em).toLocaleDateString("en-CA", { timeZone: "America/Sao_Paulo" })}T00:00:00-03:00`; // hoje em Brasília (sem horário de verão)
  const { count } = await db.from("vendedor_funil").select("id", { count: "exact", head: true }).eq("vendedor", f.vendedor).eq("etapa", "abriu").gte("criado_em", meia).lte("id", f.id);
  const hora = new Date(f.criado_em).toLocaleTimeString("pt-BR", { timeZone: "America/Sao_Paulo", hour: "2-digit", minute: "2-digit" });
  return { title: `QR lido: ${vt.txt.replace(/^(vendedor|dono de lancha) /, "")}`, body: `Alguém abriu o QR/link do ${vt.txt} às ${hora} (${count || 1}ª leitura hoje).` };
}
async function leitura(id: number, ver: boolean) {
  const { data: f0 } = await db.from("vendedor_funil").select("*").eq("id", id).maybeSingle();
  if (!f0 || f0.etapa !== "abriu") return { erro: "id" };
  if (ver) return { push: await montarLeitura(f0), ja_avisado: f0.aviso_em };
  if (Date.now() - Date.parse(f0.criado_em) > 6 * 3600e3) return { velha: true };
  const { data: f } = await db.from("vendedor_funil").update({ aviso_em: new Date().toISOString() }).eq("id", id).is("aviso_em", null).select("*").maybeSingle();
  if (!f) return { ja: true };
  const m = await montarLeitura(f);
  const { data: adm } = await db.from("admins").select("user_id");
  const { data: subs } = await db.from("push_subs").select("endpoint, p256dh, auth, lang").in("user_id", (adm || []).map((x: any) => x.user_id));
  return { push: await push(subs || [], () => m, `qr-lido-${id}`), msg: m };
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ erro: "metodo" }, 405);
  const ch = req.headers.get("x-chave") || "";
  const cfg = ch ? (await db.from("resgate_config").select("chave").eq("id", 1).maybeSingle()).data : null;
  if (!(cfg?.chave && ch === cfg.chave)) return json({ erro: "chave" }, 403);
  const b = await req.json().catch(() => ({}));
  try {
    if (b.acao === "enviar") return json(await enviar());
    if (b.acao === "leitura" && Number(b.id) > 0) return json(await leitura(Number(b.id), b.ver === true));
    // teste sem mandar nada: {acao:"ver", id} de um aviso da fila, ou {acao:"ver", cliente, vendedor} (uuid) como se fosse agora
    const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
    if (b.acao === "ver" && Number(b.id) > 0) {
      const { data: a } = await db.from("avisos_cadastro_vendedor").select("*").eq("id", Number(b.id)).maybeSingle();
      if (!a) return json({ erro: "id" }, 404);
      const vm = await montarVend(a);
      return json({ ...(await montar(a)), vendedor: { pt: vm.msg("pt"), en: vm.msg("en"), es: vm.msg("es") } });
    }
    if (b.acao === "ver" && UUID.test(String(b.cliente)) && UUID.test(String(b.vendedor))) {
      const a = { cliente: b.cliente, vendedor: b.vendedor, criado_em: new Date().toISOString() };
      const vm = await montarVend(a);
      return json({ ...(await montar(a)), vendedor: { pt: vm.msg("pt"), en: vm.msg("en"), es: vm.msg("es") } });
    }
    return json({ erro: "acao" }, 400);
  } catch (e) {
    console.error(e);
    return json({ erro: "falhou" }, 500);
  }
});
