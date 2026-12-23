// Búzios Lanchas: entrar com o celular (WhatsApp) e a senha.
// Toda conta tem e-mail no Supabase; quem se cadastrou só com o WhatsApp tem um e-mail que não existe (@sem-email...), que nunca recebe nada.
// POST { tel, senha }        -> a sessão (igual ao login por e-mail), { erro: "sem_conta" }, { erro: "senha" }, { erro: "google" } ou { erro: "confirmar", email }
// POST { tel, recuperar: 1 } -> manda o e-mail de nova senha para a conta desse celular (devolve o e-mail só mascarado), ou { erro: "sem_email" } (troca pelo WhatsApp)
// O e-mail da conta nunca volta para quem só sabe o celular.
import { createClient } from "npm:@supabase/supabase-js@2.45.4";

const URL_SB = Deno.env.get("SUPABASE_URL")!, ANON = Deno.env.get("SUPABASE_ANON_KEY")!;
const db = createClient(URL_SB, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
const CORS = { "access-control-allow-origin": "*", "access-control-allow-headers": "authorization, apikey, content-type, x-client-info", "access-control-allow-methods": "POST, OPTIONS" };
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...CORS, "content-type": "application/json" } });
const dig = (x: unknown) => String(x || "").replace(/\D/g, "");
// e-mail só com o começo e o domínio (ro•••@gmail.com), para a pessoa saber onde procurar o link
const mascara = (e: string) => { const [u, d] = e.split("@"); return `${u.slice(0, 2)}•••@${d}`; };
const SEM = "@sem-email.lanchaembuzios.com.br";

// contas com esse celular: clientes (WhatsApp do cadastro) e equipe (perfis, marinheiros, freelancers)
async function contas(d: string, equipe = true, semSenha = new Set<string>(), soGoogle = new Set<string>()) {
  const ids = new Set<string>();
  // revisão 2026-12-21: a busca é feita no banco (a mesma função do cadastro-whatsapp); ler a tabela inteira parava em 1000 linhas
  // e, passando disso, quem ficasse de fora receberia "sem conta". Se a função falhar, vale o jeito antigo
  const { data: cc, error: ce } = await db.rpc("conta_do_celular", { t: d });
  if (!ce && Array.isArray(cc)) cc.forEach((c: any) => { if (c.user_id) ids.add(c.user_id); });
  else {
    const { data: cs } = await db.from("clientes").select("user_id, whatsapp");
    (cs || []).forEach(c => { if (dig(c.whatsapp) === d) ids.add(c.user_id); });
    const { data: ps } = await db.from("perfis").select("user_id, telefone");
    (ps || []).forEach(p => { if (dig(p.telefone) === d) ids.add(p.user_id); });
  }
  // marinheiros fixos e freelancers: o celular que o dono cadastrou fica só nessas tabelas (2026-11-14)
  // só para entrar com senha: o e-mail de nova senha não sai pelo celular que o dono digitou (revisão de segurança 2026-11-15)
  if (equipe) for (const t of ["marinheiros", "freelancers"]) {
    const { data: ms } = await db.from(t).select("user_id, telefone");
    (ms || []).forEach(m => { if (m.user_id && dig(m.telefone) === d) ids.add(m.user_id); });
  }
  const emails: string[] = [];
  for (const id of [...ids].slice(0, 3)) {
    const { data } = await db.auth.admin.getUserById(id);
    const u = data?.user; if (!u?.email) continue;
    // conta só com WhatsApp que começou a pôr um e-mail e não confirmou: volta para sem e-mail, para conseguir entrar
    if (u.user_metadata?.email_pendente && !u.email_confirmed_at) {
      const { data: c } = await db.from("clientes").select("whatsapp, whatsapp_ok_em").eq("user_id", id).maybeSingle();
      if (c?.whatsapp_ok_em) {
        const email = `wa${dig(c.whatsapp)}${SEM}`;
        await db.auth.admin.updateUserById(id, { email, email_confirm: true, user_metadata: { email_pendente: null } });
        emails.push(email); continue;
      }
    }
    if (u.user_metadata?.sem_senha) semSenha.add(u.email);
    // criada pelo botão do Google e ainda sem senha (caso Paula 20/12/2026)
    if ((u.identities || []).some(i => i.provider === "google") && (await db.rpc("_conta_so_google", { e: u.email })).data === true) soGoogle.add(u.email);
    emails.push(u.email);
  }
  return emails;
}

Deno.serve(async req => {
  if (req.method === "OPTIONS") return new Response(null, { headers: CORS });
  try {
    const { tel, senha, recuperar, volta } = await req.json().catch(() => ({}));
    const d = dig(tel);
    if (d.length < 10 || d.length > 15) return json({ erro: "tel" }, 400);
    const semSenha = new Set<string>(), soGoogle = new Set<string>();
    const emails = await contas(d, !recuperar, semSenha, soGoogle);
    if (!emails.length) return json({ erro: "sem_conta" });
    if (recuperar) {
      const reais = emails.filter(e => !e.endsWith(SEM));
      if (!reais.length) return json({ erro: "sem_email" });
      const to = typeof volta === "string" && volta.startsWith("https://www.lanchaembuzios.com.br/") ? volta : "https://www.lanchaembuzios.com.br/login/";
      for (const email of reais) await fetch(`${URL_SB}/auth/v1/recover?redirect_to=${encodeURIComponent(to)}`, { method: "POST", headers: { apikey: ANON, "content-type": "application/json" }, body: JSON.stringify({ email }) });
      return json({ ok: true, para: reais.map(mascara).join(", ") });
    }
    if (typeof senha !== "string" || !senha) return json({ erro: "senha" });
    // segurança 23/12: no máximo 10 tentativas de senha por hora para o mesmo celular (contadas no banco, valem mesmo em paralelo).
    // Se o banco não responder, o login segue como antes (não trava ninguém por falha nossa).
    const { data: tent, error: et } = await db.rpc("login_cel_tentar", { t: d });
    if (et) console.error("login_cel_tentar", et.message);
    else if (tent === null) return json({ erro: "muitas" }, 429);
    const ip = (req.headers.get("x-forwarded-for") || "").split(",")[0].trim();
    for (const email of emails) {
      const r = await fetch(`${URL_SB}/auth/v1/token?grant_type=password`, { method: "POST", headers: { apikey: ANON, "content-type": "application/json", ...(ip ? { "x-forwarded-for": ip } : {}) }, body: JSON.stringify({ email, password: senha }) });
      const j = await r.json().catch(() => ({}));
      if (r.ok && j.access_token) {
        // entrou com senha: a pessoa já escolheu uma (ex.: trocou no perfil), então a conta deixa de ser "sem senha"
        if (semSenha.has(email) && j.user?.id) await db.auth.admin.updateUserById(j.user.id, { user_metadata: { sem_senha: null } });
        if (tent) await db.rpc("login_cel_acertou", { i: tent }).then(({ error }) => { if (error) console.error("login_cel_acertou", error.message); });
        return json(j);
      }
      if (/confirm/i.test(`${j.error_code || ""} ${j.msg || j.message || j.error_description || ""}`)) return json({ erro: "confirmar", email });
      if (r.status === 429) return json({ erro: "muitas" }, 429);
      if (j.error_code === "user_banned") return json({ erro: "bloqueado" }); // conta bloqueada pelo administrador (Rodrigo 2026-10-25)
    }
    await new Promise(r => setTimeout(r, 800)); // senha errada: segura um pouco para dificultar tentativas em sequência
    // conta criada pelo link da pré-reserva que ainda não escolheu senha (Rodrigo 2026-12-01): o app manda o código no WhatsApp
    // para criar a senha, em vez de dizer "senha incorreta" para quem nunca criou uma
    if (emails.length === 1 && semSenha.has(emails[0])) return json({ erro: "sem_senha" });
    // conta do Google: o app mostra "Toque em Entrar com Google" (ou criar a senha pelo WhatsApp), não "senha incorreta"
    if (emails.every(e => soGoogle.has(e))) return json({ erro: "google" });
    return json({ erro: "senha" });
  } catch (e) {
    console.error(e);
    return json({ erro: "falhou" }, 500);
  }
});
