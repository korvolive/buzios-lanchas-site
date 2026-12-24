// Búzios Lanchas: segunda etapa da conta de administrador (Rodrigo 2026-12-23).
// No computador: código de 6 dígitos no e-mail. No app do celular: aparelho de confiança, liberado pelo Face ID.
// Quem barra de verdade é o banco (e_admin) e as funções do servidor (admin_passa): esta função só confirma o login.
// Tabelas e regras: supabase/sql/2026-12-23_admin-segunda-etapa.sql. A trava nasce desligada (admin_2fa_cfg.ligado).
// POST com o token do administrador:
//   {acao:"enviar"}                      -> manda o código ao e-mail da conta (1 por minuto, 5 por hora; vale 10 min)
//   {acao:"confirmar", codigo, lembrar}  -> confirma este login (vale até sair da conta); lembrar=true devolve o segredo do aparelho (só o app guarda)
//   {acao:"aparelho", segredo}           -> confirma este login pelo aparelho de confiança (o app só envia depois do Face ID)
//   {acao:"ligar"} / {acao:"desligar"}   -> liga ou desliga a trava; só de um login já confirmado
//   {acao:"sair_outros"}                 -> esquece os outros logins confirmados e todos os aparelhos de confiança
// Emergência (conta trancada): update public.admin_2fa_cfg set ligado = false where id = 1;
// Sem dados pessoais nos registros (só ids).
import { createClient } from "npm:@supabase/supabase-js@2.45.4";

const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
const CORS = { "access-control-allow-origin": "*", "access-control-allow-headers": "authorization, apikey, content-type, x-client-info", "access-control-allow-methods": "POST, OPTIONS" };
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...CORS, "content-type": "application/json" } });
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
// Rodrigo 2026-12-23: quem já confirmou não cai; a confirmação vale enquanto o login durar (sair e entrar de novo pede outra vez)
const DIAS = 3650, MIN_CODIGO = 10, MAX_TENT = 5, MAX_HORA = 5;

const hex = (b: ArrayBuffer | Uint8Array) => [...new Uint8Array(b as ArrayBuffer)].map(x => x.toString(16).padStart(2, "0")).join("");
const sha = async (s: string) => hex(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s)));
// login (session_id) de dentro do token. O token já foi conferido pelo getUser antes de chegar aqui.
function sidJwt(tok: string): string | null {
  try {
    const p = tok.split(".")[1].replace(/-/g, "+").replace(/_/g, "/");
    const s = JSON.parse(atob(p + "=".repeat((4 - (p.length % 4)) % 4))).session_id;
    return typeof s === "string" && UUID.test(s) ? s : null;
  } catch { return null; }
}
function codigoNovo(): string {
  const a = new Uint32Array(1);
  for (;;) { crypto.getRandomValues(a); if (a[0] < 4_000_000_000) return String(a[0] % 1_000_000).padStart(6, "0"); } // sem viés
}
const ate = () => new Date(Date.now() + DIAS * 864e5).toISOString();

const MAIL: Record<string, (c: string) => any> = {
  pt: c => ({ oi: "Olá!", texto: "Use este código para confirmar a entrada na conta de administrador da Búzios Lanchas.", linhas: [`Código: ${c}`, `Vale por ${MIN_CODIGO} minutos.`], nota: "Se não foi você que tentou entrar, troque a senha da conta agora. Ninguém da Búzios Lanchas pede este código.", botao: "Abrir o painel" }),
  en: c => ({ oi: "Hi!", texto: "Use this code to confirm sign-in to the Búzios Lanchas administrator account.", linhas: [`Code: ${c}`, `Valid for ${MIN_CODIGO} minutes.`], nota: "If you did not try to sign in, change the account password now. Nobody at Búzios Lanchas asks for this code.", botao: "Open the panel" }),
  es: c => ({ oi: "¡Hola!", texto: "Usa este código para confirmar la entrada en la cuenta de administrador de Búzios Lanchas.", linhas: [`Código: ${c}`, `Vale por ${MIN_CODIGO} minutos.`], nota: "Si no fuiste tú quien intentó entrar, cambia la contraseña de la cuenta ahora. Nadie de Búzios Lanchas pide este código.", botao: "Abrir el panel" }),
};
const ASSUNTO: Record<string, string> = { pt: "Código de acesso do administrador", en: "Administrator access code", es: "Código de acceso del administrador" };

// mesmo caminho dos avisos de segurança: o modelo "Magic Link" mostra user_metadata.msg
async function emailCodigo(u: any, cod: string) {
  const meta = { ...(u.user_metadata || {}) };
  const lang = ["pt", "en", "es"].includes(meta.lang) ? meta.lang : "pt";
  await db.auth.admin.updateUserById(u.id, { user_metadata: { ...meta, msg: { lang, ...MAIL[lang](cod) }, assunto: ASSUNTO[lang] } });
  // 2026-12-23: o envio falhou uma vez por queda passageira do provedor de e-mail (DNS). Tenta até 3 vezes antes de desistir.
  let error: any = null;
  for (let i = 0; i < 3; i++) {
    ({ error } = await db.auth.signInWithOtp({ email: u.email, options: { shouldCreateUser: false, emailRedirectTo: "https://www.lanchaembuzios.com.br/login/" } }));
    if (!error || /rate limit|security purposes/i.test(error.message || "")) break; // limite de envio: repetir não ajuda
    await new Promise(r => setTimeout(r, 1500));
  }
  await db.auth.admin.updateUserById(u.id, { user_metadata: { ...meta, msg: null, assunto: null } });
  if (error) {
    console.error("admin-2fa email", error.message);
    // o serviço de e-mail só manda 1 por minuto para a mesma conta: não é falha, é só esperar os segundos que ele diz
    const m = /after (\d+) seconds?/i.exec(error.message || "");
    return m ? { espere: Math.min(60, +m[1] || 60) } : false;
  }
  return true;
}

async function confirmaSessao(uid: string, sid: string, via: "email" | "aparelho") {
  const { error } = await db.from("admin_2fa_sessoes").upsert({ sessao: sid, user_id: uid, via, criado_em: new Date().toISOString(), ate: ate() }, { onConflict: "sessao" });
  if (error) throw new Error(error.message);
  await db.from("admin_2fa_sessoes").delete().lt("ate", new Date().toISOString()); // limpeza dos vencidos
}
const sessaoOk = async (uid: string, sid: string) =>
  !!(await db.from("admin_2fa_sessoes").select("sessao").eq("sessao", sid).eq("user_id", uid).gt("ate", new Date().toISOString()).maybeSingle()).data;

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json({ erro: "metodo" }, 405);
  try {
    const tok = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
    const u = tok ? (await db.auth.getUser(tok)).data?.user : null;
    if (!u) return json({ erro: "login" }, 401);
    if (!(await db.from("admins").select("user_id").eq("user_id", u.id).maybeSingle()).data) return json({ erro: "proibido" }, 403);
    const sid = sidJwt(tok);
    if (!sid) return json({ erro: "login" }, 401);
    const b = await req.json().catch(() => ({}));
    const acao = String(b?.acao || "");
    const { data: cfg } = await db.from("admin_2fa_cfg").select("ligado, email").eq("id", 1).maybeSingle();
    if (!cfg) return json({ erro: "sem_banco" }, 503);

    if (acao === "enviar") {
      if (!u.email || !u.email_confirmed_at || /@sem-email\./.test(u.email)) return json({ erro: "sem_email" }, 409);
      // com a trava ligada, o código só vai para o e-mail travado ao ligar (trocar o e-mail da conta não desvia o código)
      if (cfg.ligado && cfg.email && cfg.email.toLowerCase() !== u.email.toLowerCase()) return json({ erro: "email_trocado" }, 409);
      const agora = Date.now();
      const { data: ant } = await db.from("admin_2fa_codigos").select("enviado_em, envios, janela_em").eq("user_id", u.id).maybeSingle();
      let envios = 1, janela = new Date(agora).toISOString();
      if (ant) {
        if (agora - Date.parse(ant.enviado_em) < 60_000) return json({ erro: "espere" }, 429);
        if (agora - Date.parse(ant.janela_em) < 3_600_000) {
          if (ant.envios >= MAX_HORA) return json({ erro: "muitas" }, 429);
          envios = ant.envios + 1; janela = ant.janela_em;
        }
      }
      const cod = codigoNovo();
      const { error } = await db.from("admin_2fa_codigos").upsert({ user_id: u.id, hash: await sha(cod + ":" + u.id), expira: new Date(agora + MIN_CODIGO * 60_000).toISOString(), tentativas: 0, enviado_em: new Date(agora).toISOString(), envios, janela_em: janela }, { onConflict: "user_id" });
      if (error) throw new Error(error.message);
      const env = await emailCodigo(u, cod);
      if (env !== true) {
        await db.from("admin_2fa_codigos").delete().eq("user_id", u.id); // não saiu: o pedido não conta
        if (env) return json({ erro: "espere", seg: env.espere }, 429);
        return json({ erro: "email_falhou" }, 502);
      }
      const [a, d] = u.email.split("@");
      return json({ ok: true, para: `${a.slice(0, 2)}***@${d}` });
    }

    if (acao === "confirmar") {
      const cod = String(b?.codigo || "").replace(/\D/g, "");
      if (cod.length !== 6) return json({ erro: "codigo" }, 400);
      const { data: c } = await db.from("admin_2fa_codigos").select("hash, expira, tentativas").eq("user_id", u.id).maybeSingle();
      if (!c || Date.parse(c.expira) < Date.now()) return json({ erro: "expirou" }, 410);
      if (c.tentativas >= MAX_TENT) return json({ erro: "muitas" }, 429);
      // conta a tentativa antes de conferir (duas tentativas ao mesmo tempo não passam do limite)
      const { data: t } = await db.from("admin_2fa_codigos").update({ tentativas: c.tentativas + 1 }).eq("user_id", u.id).eq("tentativas", c.tentativas).select("user_id").maybeSingle();
      if (!t) return json({ erro: "codigo" }, 400);
      if ((await sha(cod + ":" + u.id)) !== c.hash) return json({ erro: "codigo", restam: MAX_TENT - c.tentativas - 1 }, 400);
      await db.from("admin_2fa_codigos").delete().eq("user_id", u.id);
      await confirmaSessao(u.id, sid, "email");
      let segredo: string | undefined;
      if (b?.lembrar === true) {
        segredo = hex(crypto.getRandomValues(new Uint8Array(32)));
        const { error } = await db.from("admin_2fa_aparelhos").insert({ user_id: u.id, hash: await sha(segredo), nome: String(b?.nome || "").slice(0, 60) || null });
        if (error) segredo = undefined;
      }
      console.log("admin-2fa confirmado", { por: u.id, via: "email", aparelho: !!segredo });
      return json({ ok: true, ...(segredo ? { segredo } : {}) });
    }

    if (acao === "aparelho") {
      const seg = String(b?.segredo || "");
      if (!/^[0-9a-f]{64}$/.test(seg)) return json({ erro: "aparelho" }, 400);
      const { data: ap } = await db.from("admin_2fa_aparelhos").select("id").eq("hash", await sha(seg)).eq("user_id", u.id).is("revogado_em", null).maybeSingle();
      if (!ap) return json({ erro: "aparelho" }, 403);
      await db.from("admin_2fa_aparelhos").update({ usado_em: new Date().toISOString() }).eq("id", ap.id);
      await confirmaSessao(u.id, sid, "aparelho");
      console.log("admin-2fa confirmado", { por: u.id, via: "aparelho" });
      return json({ ok: true });
    }

    if (acao === "ligar" || acao === "desligar" || acao === "sair_outros") {
      if (!(await sessaoOk(u.id, sid))) return json({ erro: "confirme" }, 403);
      if (acao === "ligar") {
        if (!u.email || !u.email_confirmed_at || /@sem-email\./.test(u.email)) return json({ erro: "sem_email" }, 409);
        const { error } = await db.from("admin_2fa_cfg").update({ ligado: true, email: u.email, ligado_em: new Date().toISOString(), atualizado_em: new Date().toISOString() }).eq("id", 1);
        if (error) throw new Error(error.message);
      } else if (acao === "desligar") {
        const { error } = await db.from("admin_2fa_cfg").update({ ligado: false, atualizado_em: new Date().toISOString() }).eq("id", 1);
        if (error) throw new Error(error.message);
      } else {
        await db.from("admin_2fa_sessoes").delete().eq("user_id", u.id).neq("sessao", sid);
        await db.from("admin_2fa_aparelhos").update({ revogado_em: new Date().toISOString() }).eq("user_id", u.id).is("revogado_em", null);
      }
      console.log("admin-2fa " + acao, { por: u.id });
      return json({ ok: true });
    }
    return json({ erro: "acao" }, 400);
  } catch (e) {
    console.error("admin-2fa", (e as Error)?.message);
    return json({ erro: "falhou" }, 500);
  }
});
