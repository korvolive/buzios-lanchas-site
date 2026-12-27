// Búzios Lanchas: conta só com o WhatsApp, sem e-mail (Rodrigo, 2026-10-23).
// O cliente confirma o celular com um código de 6 números no WhatsApp oficial; o e-mail fica opcional.
// Por dentro, a conta ganha um e-mail que não existe (wa<celular>@sem-email.lanchaembuzios.com.br): ninguém manda nada para ele.
// POST { acao: "status" }                                   -> { ativo }
// POST { acao: "enviar", tel, lang, para: "cadastro"|"senha" } -> { ok } | { erro: "ja_tem" | "sem_conta" | "espere" | "limite" | "tel" | "nao_configurado" | "envio" }
// POST { acao: "criar", tel, codigo, senha | sem_senha:true, nome, cpf?, whatsapp, nascimento?, lang } -> a sessão | { erro: "codigo" | "tentativas" | "ja_tem" | "tel_ja" | "cpf_ja" | "cpf" | "dados" | "senha_fraca" }
// POST { acao: "trocar", tel, codigo, senha }               -> a sessão | { erro: "codigo" | "tentativas" | "sem_conta" | "dados" | "senha_fraca" }
// POST { acao: "email", novo } (logado, conta sem e-mail)   -> { ok } (manda o código de confirmação para o e-mail novo) | { erro: "email" | "usado" | "tem_email" }
// POST { acao: "conta_google", email }                     -> { google } (o e-mail é de conta que só entra pelo Google: o app avisa)
// POST { acao: "email_cancelar" } (logado)                  -> { ok } (volta a conta para sem e-mail, se o novo não foi confirmado)
// POST { acao: "juntar_enviar", tel, lang } (logado, conta sem cadastro de cliente) -> { ok } manda o código para o WhatsApp de outra conta
// POST { acao: "juntar", tel, codigo }   (logado) -> a sessão da conta do WhatsApp, agora com o e-mail desta (a conta vazia é apagada)
//                                            | { erro: "tem_email", email } (a outra conta já tem um e-mail de verdade)
// POST { acao: "lead_enviar", tel, lang } -> { ok } | { ok, ja } | { erro: "ja_tem" | "sem_lead" | ... }  quem entrou pelo link de vendedor/parceiro
//                                            (o site já gravou o contato com criar_lead_vendedor) pede o código para liberar os valores
// POST { acao: "lead", tel, codigo, cod, nome, email } -> { ok } marca vendedor_leads.wa_ok_em (WhatsApp confirmado: o contato fica 12 meses com o vendedor do código cod,
//                                            com o nome e o e-mail que o próprio cliente digitou)
// POST { acao: "link_info", w } -> { ok, tel, nome, conta } quem abriu o link do aviso do passeio (w = wa_provas.token, só foi para aquele número)
// POST { acao: "criar_link", w, senha, nome, cpf, whatsapp, nascimento, lang } -> a sessão (conta com o WhatsApp já confirmado, sem código;
//                                            Rodrigo 2026-10-27) | { erro: "link" | "ja_tem" | "tel_ja" | "cpf_ja" | "cpf" | "dados" }
//   "lead" também devolve { prova }: o cadastro feito depois no mesmo aparelho já nasce com o WhatsApp confirmado.
// Segredos: WA_TOKEN, WA_PHONE_ID, WA_ATIVO=1 (os mesmos da whatsapp-codigo).
import { createClient } from "npm:@supabase/supabase-js@2.45.4";

const URL_SB = Deno.env.get("SUPABASE_URL")!, ANON = Deno.env.get("SUPABASE_ANON_KEY")!;
const db = createClient(URL_SB, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
const CORS = { "access-control-allow-origin": "*", "access-control-allow-headers": "authorization, apikey, content-type, x-client-info", "access-control-allow-methods": "POST, OPTIONS" };
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...CORS, "content-type": "application/json" } });
const TOKEN = Deno.env.get("WA_TOKEN") || "", PHONE = Deno.env.get("WA_PHONE_ID") || "", TEMPLATE = Deno.env.get("WA_TEMPLATE") || "codigo_verificacao";
const ATIVO = !!(TOKEN && PHONE && Deno.env.get("WA_ATIVO") === "1");
const LANG: Record<string, string> = { pt: "pt_BR", en: "en", es: "es" };
const SEM = "@sem-email.lanchaembuzios.com.br";
const dig = (s: unknown) => String(s || "").replace(/\D/g, "");
const VALIDO_MIN = 30;

async function sha(s: string) {
  const b = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
  return [...new Uint8Array(b)].map(x => x.toString(16).padStart(2, "0")).join("");
}
/* reenviar dentro de 30 minutos manda o MESMO código (Rodrigo 2026-10-29: dois códigos diferentes confundem). O código sai de um HMAC
   (chave só do servidor) sobre o celular e a hora em que ele vence, então dá para refazê-lo sem guardar o número no banco */
const CHAVE = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
async function codigoDe(s: string) {
  const k = await crypto.subtle.importKey("raw", new TextEncoder().encode(CHAVE), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const b = new Uint8Array(await crypto.subtle.sign("HMAC", k, new TextEncoder().encode(s)));
  return String((b[0] * 16777216 + b[1] * 65536 + b[2] * 256 + b[3]) % 1000000).padStart(6, "0");
}
const contas = async (t: string) => ((await db.rpc("conta_do_celular", { t })).data || []) as { user_id: string; cliente: boolean; wa_ok: boolean }[];
/* conta da equipe ou do painel nunca troca a senha pelo WhatsApp: troca pelo e-mail (revisão de segurança 2026-11-16) */
const daEquipe = async (u: string) => !!(await db.rpc("e_equipe", { u })).data || !!(await db.from("papeis_painel").select("user_id").eq("user_id", u).maybeSingle()).data;
const sessao = async (email: string, password: string) => {
  const r = await fetch(`${URL_SB}/auth/v1/token?grant_type=password`, { method: "POST", headers: { apikey: ANON, "content-type": "application/json" }, body: JSON.stringify({ email, password }) });
  return r.json().catch(() => ({}));
};
/* senha recusada pelo Auth (weak_password): volta "senha_fraca" e não "falhou", que a tela mostrava como "Sem conexão" (caso Pamela 2026-12-01).
   Rodrigo quer senha livre: a proteção de senhas vazadas do Supabase Auth fica desligada (workflow supabase-auth.yml). */
const erroConta = (e: { code?: string; message?: string } | null | undefined) => {
  const x = `${e?.code || ""} ${e?.message || ""}`;
  return /weak_password|weak|pwned|easy to guess/i.test(x) ? "senha_fraca" : /already|registered|exists/i.test(x) ? "ja_tem" : "falhou";
};
async function mandaCodigo(t: string, para: string, lang: string) {
  const { data: w } = await db.from("wa_cadastro").select("hash, expira_em, tentativas").eq("tel_dig", t).maybeSingle();
  const { data: res } = await db.rpc("wa_reservar_tel", { t }).maybeSingle();
  if (!res) {
    const { data: w } = await db.from("wa_cadastro").select("ultimo_envio").eq("tel_dig", t).maybeSingle();
    return json({ erro: w && Date.now() - new Date(w.ultimo_envio).getTime() < 60000 ? "espere" : "limite" }, 429);
  }
  /* código ainda valendo para a mesma finalidade (sem esgotar as tentativas): manda o mesmo de novo */
  const velhoMs = w && w.hash && w.tentativas < 5 ? new Date(w.expira_em).getTime() : 0;
  const velho = velhoMs > Date.now() ? await codigoDe(`${t}:${para}:${velhoMs}`) : "";
  const mesmo = !!velho && (await sha(`${t}:${velho}:${para}`)) === w!.hash;
  const expMs = mesmo ? velhoMs : Date.now() + VALIDO_MIN * 60000, cod = mesmo ? velho : await codigoDe(`${t}:${para}:${expMs}`);
  if (mesmo) await db.from("wa_cadastro").update({ hash: w!.hash, expira_em: w!.expira_em, tentativas: w!.tentativas }).eq("tel_dig", t); /* a reserva apagou o código */
  const r = await fetch(`https://graph.facebook.com/v21.0/${PHONE}/messages`, {
    method: "POST", headers: { authorization: `Bearer ${TOKEN}`, "content-type": "application/json" },
    body: JSON.stringify({ messaging_product: "whatsapp", to: t, type: "template", template: { name: TEMPLATE, language: { code: LANG[lang] || "pt_BR" },
      components: [{ type: "body", parameters: [{ type: "text", text: cod }] }, { type: "button", sub_type: "url", index: "0", parameters: [{ type: "text", text: cod }] }] } }),
  });
  if (!r.ok) { console.error("whatsapp", r.status, (await r.text()).slice(0, 400)); return json({ erro: "envio" }, 502); }
  if (!mesmo) await db.from("wa_cadastro").update({ hash: await sha(`${t}:${cod}:${para}`), expira_em: new Date(expMs).toISOString(), tentativas: 0 }).eq("tel_dig", t);
  return json({ ok: true });
}
// confere o código (no máximo 5 tentativas, contadas no banco antes de conferir)
async function confere(t: string, codigo: unknown, para: string) {
  const { data: w } = await db.rpc("wa_tentativa_tel", { t }).maybeSingle();
  if (!w) return "tentativas";
  if (!w.hash || (await sha(`${t}:${dig(codigo)}:${para}`)) !== w.hash) return "codigo";
  usados.set(t, { expira_em: w.expira_em, tentativas: w.tentativas });
  await db.from("wa_cadastro").update({ expira_em: new Date().toISOString(), tentativas: 5 }).eq("tel_dig", t);
  return "";
}
// código certo, mas a conta não saiu (senha fraca, CPF repetido): o mesmo código volta a valer, com as tentativas já contadas (revisão 2026-12-21);
// antes a pessoa corrigia a senha, mandava de novo e caía em "tentativas", tendo que pedir outro código
const usados = new Map<string, { expira_em: string; tentativas: number }>();
async function devolve(t: string) {
  const u = usados.get(t); usados.delete(t);
  if (u) await db.from("wa_cadastro").update({ expira_em: u.expira_em, tentativas: u.tentativas }).eq("tel_dig", t);
}

Deno.serve(async req => {
  if (req.method === "OPTIONS") return new Response(null, { headers: CORS });
  try {
    const b = await req.json().catch(() => ({}));
    if (b.acao === "status") return json({ ativo: ATIVO });

    // ----- conta logada sem e-mail: colocar um e-mail (com confirmação por código) ou desistir dele
    if (b.acao === "email" || b.acao === "email_cancelar") {
      const token = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
      const u = (await db.auth.getUser(token)).data?.user;
      if (!u) return json({ erro: "login" }, 401);
      const { data: c } = await db.from("clientes").select("whatsapp, whatsapp_ok_em").eq("user_id", u.id).maybeSingle();
      const semEmail = (u.email || "").endsWith(SEM), pend = !!u.user_metadata?.email_pendente;
      if (b.acao === "email_cancelar") {
        if (pend && !u.email_confirmed_at && c?.whatsapp_ok_em)
          await db.auth.admin.updateUserById(u.id, { email: `wa${dig(c.whatsapp)}${SEM}`, email_confirm: true, user_metadata: { email_pendente: null } });
        return json({ ok: true });
      }
      if (!semEmail && !pend) return json({ erro: "tem_email" });
      const novo = String(b.novo || "").trim().toLowerCase();
      if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(novo) || novo.endsWith(SEM)) return json({ erro: "email" });
      const { error } = await db.auth.admin.updateUserById(u.id, { email: novo, email_confirm: false, user_metadata: { email_pendente: true } });
      if (error) return json({ erro: /already|registered|exists/i.test(error.message) ? "usado" : "email" });
      await db.rpc("email_desconfirmar", { u: u.id }); // só vale depois do código
      // o código chega pelo modelo "Confirm signup" (o mesmo do cadastro com e-mail)
      await fetch(`${URL_SB}/auth/v1/resend`, { method: "POST", headers: { apikey: ANON, "content-type": "application/json" }, body: JSON.stringify({ type: "signup", email: novo }) });
      return json({ ok: true, email: novo });
    }

    // ----- link que o número oficial mandou só para aquele WhatsApp (ou que o próprio cliente ganhou ao confirmar o código):
    // abrir por ele já confirma o WhatsApp, sem código (Rodrigo 2026-10-27). Vale 30 dias e uma conta só.
    if (b.acao === "link_info" || b.acao === "criar_link") {
      const w = String(b.w || "");
      if (!/^[0-9a-f-]{36}$/i.test(w)) return json({ erro: "link" }, 400);
      const { data: p } = await db.from("wa_provas").select("tel_dig, usado_em, criado_em").eq("token", w).maybeSingle();
      if (!p || p.usado_em || Date.now() - new Date(p.criado_em).getTime() > 30 * 864e5) return json({ erro: "link" }, 400);
      const tl = p.tel_dig;
      if (b.acao === "link_info") {
        const { data: cv } = await db.from("convites").select("nome").eq("tel_dig", tl).order("criado_em", { ascending: false }).limit(1).maybeSingle();
        return json({ ok: true, tel: tl, nome: cv?.nome || "", conta: (await contas(tl)).length > 0 });
      }
      const nome = String(b.nome || "").replace(/\s+/g, " ").trim(), senha = String(b.senha || ""), cpf = dig(b.cpf) || null, nasc = String(b.nascimento || "");
      const whatsapp = String(b.whatsapp || "").trim();
      if (nome.length < 5 || !nome.includes(" ") || senha.length < 6 || (nasc && !/^\d{4}-\d{2}-\d{2}$/.test(nasc))) return json({ erro: "dados" }, 400); // nascimento e CPF ficam para depois
      if (dig(whatsapp) !== tl) return json({ erro: "link" }, 400); // outro número: segue o cadastro normal
      if ((await contas(tl)).length) return json({ erro: "ja_tem" });
      const { data: uso } = await db.from("wa_provas").update({ usado_em: new Date().toISOString() }).eq("token", w).is("usado_em", null).select("token").maybeSingle();
      if (!uso) return json({ erro: "link" }, 400);
      const email = `wa${tl}${SEM}`;
      const { data: nu, error } = await db.auth.admin.createUser({ email, password: senha, email_confirm: true, user_metadata: { lang: b.lang || "pt", full_name: nome, sem_email: true } });
      if (error || !nu?.user) { await db.from("wa_provas").update({ usado_em: null }).eq("token", w); return json({ erro: erroConta(error) }, 400); }
      const { error: ce } = await db.from("clientes").insert({ user_id: nu.user.id, nome, cpf, whatsapp, nascimento: nasc || null, whatsapp_ok_em: new Date().toISOString() });
      if (ce) {
        await db.auth.admin.deleteUser(nu.user.id); await db.from("wa_provas").update({ usado_em: null }).eq("token", w);
        return json({ erro: ce.code === "23505" ? (/whatsapp/i.test(ce.message) ? "tel_ja" : "cpf_ja") : /check|cpf/i.test(ce.message) ? "cpf" : "dados" }, 400);
      }
      return json(await sessao(email, senha));
    }

    // ----- link da pré-reserva que o Lucas mandou pelo WhatsApp (?c=, Rodrigo 2026-11-16, caso Elka): o link só chegou naquele
    // WhatsApp, então o número já está confirmado. Quem já tem conta vai direto para o pagamento; quem não tem só cria a senha.
    // O e-mail que o Lucas anotou fica em email_informado e só é confirmado se a pessoa tentar entrar por ele (acao "email_login").
    if (b.acao === "convite_info" || b.acao === "convite_criar") {
      const c = String(b.c || "").toLowerCase();
      if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(c)) return json({ erro: "link" }, 400);
      const { data: r0, error: e0 } = await db.rpc("_convite_pagar", { p_codigo: c });
      if (e0) { console.error("convite_pagar", e0.message); return json({ erro: "falhou" }, 500); }
      const r = r0 as { link?: string; erro?: string; precisa_conta?: boolean; nome?: string; tel?: string; wa?: string; email?: string; reusar?: string };
      if (r.erro) return json({ erro: r.erro }, 400);
      if (r.link) return json({ ok: true, link: r.link });
      if (b.acao === "convite_info") {
        // aviso do passeio (sinal já pago): a tela de senha não fala em pagamento (Rodrigo 2026-11-21, caso Oksana)
        const { data: cv } = await db.from("convites").select("bloqueio_id").eq("codigo", c).maybeSingle();
        const { data: an } = cv?.bloqueio_id ? await db.from("anotacoes").select("sinal").eq("bloqueio_id", cv.bloqueio_id).maybeSingle() : { data: null };
        return json({ ok: true, conta: false, nome: String(r.nome || "").split(/\s+/)[0] || "", pago: Number(an?.sinal || 0) > 0 });
      }
      // sem senha (Rodrigo 2026-12-01, caso Pamela: "pra que dificultar? a pessoa já tem WhatsApp"): o link só chegou naquele WhatsApp,
      // então a conta nasce com uma senha aleatória e o cliente vai direto para o pagamento. Depois ele cria a senha que quiser
      // pelo "Esqueci a senha" (código no WhatsApp). Quem digitou uma senha (app antigo) continua usando a dele.
      const semSenha = !b.senha, tl = dig(r.tel);
      const senha = semSenha ? btoa(String.fromCharCode(...crypto.getRandomValues(new Uint8Array(24)))) : String(b.senha);
      if (senha.length < 6 || senha.length > 72) return json({ erro: "senha" }, 400);
      if (tl.length < 10 || tl.length > 15) return json({ erro: "tel" }, 400);
      if ((await contas(tl)).length) return json({ erro: "ja_tem" });
      let nome = String(r.nome || "").replace(/\s+/g, " ").trim().slice(0, 80);
      if (nome.length < 2) nome = "Cliente";
      const informado = String(r.email || "").trim().toLowerCase();
      const email = `wa${tl}${SEM}`;
      const meta = { lang: b.lang || "pt", full_name: nome, sem_email: true, ...(semSenha ? { sem_senha: true } : {}), ...(/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(informado) ? { email_informado: informado } : {}) };
      // conta "esperando" do convite por e-mail (painel lançou com e-mail e o convite-email criou a conta, nunca usada):
      // vira a conta do WhatsApp em vez de nascer uma segunda (caso Maria Joy Galles 2026-12-05). _convite_pagar só manda
      // reusar conta sem login, sem e-mail confirmado, sem cadastro, sem pedido e fora da equipe.
      const reusar = /^[0-9a-f-]{36}$/i.test(String(r.reusar || "")) ? String(r.reusar) : "";
      const antes = reusar ? (await db.auth.admin.getUserById(reusar)).data?.user : null;
      if (reusar && !antes) return json({ erro: "falhou" }, 400);
      const { data: nu, error } = antes
        ? await db.auth.admin.updateUserById(antes.id, { email, password: senha, email_confirm: true, user_metadata: { ...meta, convite: null } })
        : await db.auth.admin.createUser({ email, password: senha, email_confirm: true, user_metadata: meta });
      if (error || !nu?.user) return json({ erro: erroConta(error) }, 400);
      const desfaz = async () => { if (antes) await db.auth.admin.updateUserById(antes.id, { email: antes.email, email_confirm: false }); else await db.auth.admin.deleteUser(nu.user.id); };
      const { error: ce } = await db.from("clientes").insert({ user_id: nu.user.id, nome, whatsapp: r.wa || `+${tl.slice(0, 2)} ${tl.slice(2)}`, whatsapp_ok_em: new Date().toISOString(), pais: tl.startsWith("55") ? "BR" : null });
      if (ce) { await desfaz(); return json({ erro: ce.code === "23505" ? "ja_tem" : "falhou" }, 400); }
      const { data: r1, error: e1 } = await db.rpc("_convite_pagar", { p_codigo: c, p_uid: nu.user.id });
      const link = (r1 as { link?: string } | null)?.link || "";
      if (e1 || !link) console.error("convite_pagar depois da conta", e1?.message, JSON.stringify(r1));
      return json({ ...(await sessao(email, senha)), link });
    }

    // ----- entrar com o e-mail que o Lucas anotou numa conta criada pelo link (ainda sem e-mail confirmado): confere a senha,
    // põe o e-mail na conta como pendente e manda o código de confirmação. A tela de código do login termina a confirmação.
    // ----- senha errada no login por e-mail (20/12/2026, caso Paula): a conta foi criada pelo botão do Google e nunca teve senha.
    // Só responde se é conta "só Google"; o app então mostra "Toque em Entrar com Google" em vez de "senha incorreta".
    if (b.acao === "conta_google") {
      const e = String(b.email || "").trim().toLowerCase();
      if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(e) || e.length > 200) return json({ google: false });
      await new Promise(r => setTimeout(r, 400)); // segura um pouco: não serve para varrer e-mails em sequência
      const { data } = await db.rpc("_conta_so_google", { e });
      return json({ google: data === true });
    }

    if (b.acao === "email_login") {
      const e = String(b.email || "").trim().toLowerCase(), senha = String(b.senha || "");
      if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(e) || !senha) return json({ erro: "senha" }, 400);
      const { data: uid } = await db.rpc("_uid_email_informado", { e });
      if (!uid) return json({ erro: "senha" }, 400);
      const { data: ud } = await db.auth.admin.getUserById(String(uid));
      const u = ud?.user; if (!u?.email) return json({ erro: "senha" }, 400);
      const s0 = await sessao(u.email, senha);
      if (!s0?.access_token) return json({ erro: "senha" }, 400);
      const { error } = await db.auth.admin.updateUserById(u.id, { email: e, email_confirm: false, user_metadata: { email_pendente: true, email_informado: null } });
      if (error) return json({ erro: /already|registered|exists/i.test(error.message) ? "usado" : "falhou" }, 400);
      await db.rpc("email_desconfirmar", { u: u.id });
      await fetch(`${URL_SB}/auth/v1/resend`, { method: "POST", headers: { apikey: ANON, "content-type": "application/json" }, body: JSON.stringify({ type: "signup", email: e }) });
      return json({ erro: "confirmar", email: e });
    }

    if (!ATIVO) return json({ erro: "nao_configurado" }, 503);
    const t = dig(b.tel);
    if (t.length < 10 || t.length > 15) return json({ erro: "tel" }, 400);

    // ----- trocar o telefone da própria conta (Rodrigo 2026-11-22): cliente, dono ou vendedor. Código no WhatsApp do número NOVO;
    // é a mesma conta (tudo fica ligado ao user_id), só muda o número. Passeios futuros passam a usar o número novo.
    // A troca fica registrada (telefones_trocados): aviso de segurança no e-mail e saque espera 24 h.
    if (b.acao === "telefone_enviar" || b.acao === "telefone") {
      const token = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
      const u = (await db.auth.getUser(token)).data?.user;
      if (!u) return json({ erro: "login" }, 401);
      const m = String(b.wa || "").trim().match(/^\+(\d{1,4})\s+(.+)$/);
      const wa = m ? `+${m[1]} ${dig(m[2])}` : "";
      if (!wa || dig(wa) !== t) return json({ erro: "tel" }, 400);
      if ((await contas(t)).some((x) => x.user_id !== u.id)) return json({ erro: "ja_tem" });
      const para = `troca:${u.id}`;
      if (b.acao === "telefone_enviar") return await mandaCodigo(t, para, b.lang);
      const e = await confere(t, b.codigo, para); if (e) return json({ erro: e }, e === "tentativas" ? 429 : 400);
      const { data: r, error: re } = await db.rpc("_trocar_telefone_conta", { u: u.id, novo: wa });
      if (re) { console.error("trocar telefone", re.message); return json({ erro: /unique|23505/i.test(re.message) ? "ja_tem" : "falhou" }, 400); }
      if ((u.email || "").endsWith(SEM)) // conta só com WhatsApp: o e-mail interno segue o número, para o login pelo celular
        await db.auth.admin.updateUserById(u.id, { email: `wa${t}${SEM}`, email_confirm: true });
      return json({ ok: true, ...(r as Record<string, unknown> || {}) });
    }

    if (b.acao === "enviar") {
      const para = b.para === "senha" ? "senha" : "cadastro", acc = await contas(t);
      if (para === "cadastro" && acc.length) return json({ erro: "ja_tem" });
      if (para === "senha") { const a = acc.find(x => x.cliente && x.wa_ok); if (!a || await daEquipe(a.user_id)) return json({ erro: "sem_conta" }); }
      return await mandaCodigo(t, para, b.lang);
    }

    // ----- link de vendedor/parceiro: confirmar o WhatsApp para ver os valores com desconto (Rodrigo 2026-10-26).
    // O código só sai quando o próprio cliente pede (os limites de wa_reservar_tel valem aqui também).
    if (b.acao === "lead_enviar" || b.acao === "lead") {
      const { data: l } = await db.from("vendedor_leads").select("*").eq("telefone", t).eq("origem", "link").maybeSingle(); // sem confirmar, o contato some em 24 h (cron leads-24h)
      if (!l) return json({ erro: "sem_lead" }, 400);
      if (b.acao === "lead_enviar") {
        if ((await contas(t)).some(a => a.cliente)) return json({ erro: "ja_tem" });
        if (l.wa_ok_em) return json({ ok: true, ja: true });
        return await mandaCodigo(t, "lead", b.lang);
      }
      const e = await confere(t, b.codigo, "lead"); if (e) return json({ erro: e }, e === "tentativas" ? 429 : 400);
      const upd: Record<string, unknown> = { wa_ok_em: new Date().toISOString() };
      // contato ainda sem confirmar: fica com o vendedor do link onde o cliente confirmou (Rodrigo 2026-10-26)
      if (!l.wa_ok_em && b.cod) {
        const { data: v } = await db.from("vendedores").select("user_id").eq("codigo", String(b.cod).trim().toUpperCase()).eq("ativo", true).maybeSingle();
        if (v && v.user_id !== l.vendedor) upd.vendedor = v.user_id;
      }
      // quem confirmou o código é o dono do número: valem o nome e o e-mail que ele digitou, não os de quem criou o contato antes (Rodrigo 2026-10-27)
      if (!l.wa_ok_em) {
        const nome = String(b.nome ?? "").trim().replace(/\s+/g, " "), em = String(b.email ?? "").trim().toLowerCase();
        if (nome.length >= 2 && nome.length <= 120) upd.nome = nome;
        if (em && em.length <= 200 && /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(em)) upd.email = em;
      }
      await db.from("vendedor_leads").update(upd).eq("id", l.id);
      const { data: pv } = await db.from("wa_provas").insert({ tel_dig: t, origem: "lead" }).select("token").single(); // o cadastro depois, no mesmo aparelho, já nasce com o WhatsApp confirmado
      return json({ ok: true, prova: pv?.token || null });
    }

    // ----- entrou pelo Google (ou outro e-mail) com o WhatsApp de uma conta que já existe: junta as duas (Rodrigo 2026-10-23)
    if (b.acao === "juntar_enviar" || b.acao === "juntar") {
      const token = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
      const g = (await db.auth.getUser(token)).data?.user;
      if (!g) return json({ erro: "login" }, 401);
      const gEmail = (g.email || "").toLowerCase();
      if (!g.email_confirmed_at || !gEmail || gEmail.endsWith(SEM)) return json({ erro: "dados" }, 400);
      if ((await db.from("clientes").select("user_id").eq("user_id", g.id).maybeSingle()).data) return json({ erro: "dados" }, 400); // só conta vazia
      for (const tb of ["admins", "donos", "perfis", "vendedores", "marinheiros", "freelancers"]) // conta de equipe nunca é apagada aqui
        if ((await db.from(tb).select("user_id").eq("user_id", g.id).limit(1).maybeSingle()).data) return json({ erro: "dados" }, 400);
      const o = (await contas(t)).find(a => a.cliente && a.user_id !== g.id);
      if (!o) return json({ erro: "sem_conta" });
      if (await daEquipe(o.user_id)) return json({ erro: "sem_conta" }); // conta da equipe nunca é entregue por código de WhatsApp, como na troca de senha (revisão 2026-12-21)
      if (b.acao === "juntar_enviar") return await mandaCodigo(t, "juntar", b.lang);
      const e = await confere(t, b.codigo, "juntar"); if (e) return json({ erro: e }, e === "tentativas" ? 429 : 400);
      const ou = (await db.auth.admin.getUserById(o.user_id)).data.user;
      if (!ou) return json({ erro: "sem_conta" });
      const oEmail = (ou.email || "").toLowerCase();
      if (ou.email_confirmed_at && !oEmail.endsWith(SEM) && oEmail !== gEmail) // já tem e-mail de verdade: entra com ele
        return json({ erro: "tem_email", email: oEmail.replace(/^(.{2})[^@]*/, "$1***") });
      const { error: de } = await db.auth.admin.deleteUser(g.id); // libera o e-mail; o Google passa a cair na conta antiga
      if (de) { console.error("juntar delete", de.message); return json({ erro: "falhou" }, 500); }
      const { error: ue } = await db.auth.admin.updateUserById(ou.id, { email: gEmail, email_confirm: true, user_metadata: { ...(ou.user_metadata || {}), email_pendente: null, sem_email: null } });
      if (ue) { console.error("juntar update", ue.message); return json({ erro: "falhou" }, 500); }
      await db.from("clientes").update({ whatsapp_ok_em: new Date().toISOString() }).eq("user_id", ou.id); // o código confirmou o WhatsApp
      const { data: lk, error: le } = await db.auth.admin.generateLink({ type: "magiclink", email: gEmail });
      if (le || !lk?.properties?.hashed_token) { console.error("juntar link", le?.message); return json({ erro: "falhou" }, 500); }
      const r = await fetch(`${URL_SB}/auth/v1/verify`, { method: "POST", headers: { apikey: ANON, "content-type": "application/json" }, body: JSON.stringify({ type: "magiclink", token_hash: lk.properties.hashed_token }) });
      return json(await r.json().catch(() => ({ erro: "falhou" })));
    }

    if (b.acao === "criar") {
      // reserva pelo site (Rodrigo 2026-12-27): nome + WhatsApp + código, sem senha. A conta nasce com uma senha aleatória (marcada sem_senha,
      // igual ao convite da pré-reserva) e o cliente já sai logado; a senha ele cria depois pelo código no WhatsApp, se quiser.
      const semSenha = b.sem_senha === true && !b.senha;
      const nome = String(b.nome || "").replace(/\s+/g, " ").trim(), senha = semSenha ? btoa(String.fromCharCode(...crypto.getRandomValues(new Uint8Array(24)))) : String(b.senha || ""), cpf = dig(b.cpf) || null, nasc = String(b.nascimento || "");
      const whatsapp = String(b.whatsapp || "").trim();
      if (nome.length < 5 || nome.length > 120 || !nome.includes(" ") || senha.length < 6 || (nasc && !/^\d{4}-\d{2}-\d{2}$/.test(nasc)) || dig(whatsapp) !== t) return json({ erro: "dados" }, 400); // nascimento e CPF podem ficar para depois: a janelinha "Ver valor desta data" do site cria a conta só com nome e WhatsApp (Rodrigo 2026-11-18); o app pede o resto antes do pagamento
      const e = await confere(t, b.codigo, "cadastro"); if (e) return json({ erro: e }, e === "tentativas" ? 429 : 400);
      if ((await contas(t)).length) return json({ erro: "ja_tem" });
      const email = `wa${t}${SEM}`;
      const { data: nu, error } = await db.auth.admin.createUser({ email, password: senha, email_confirm: true, user_metadata: { lang: b.lang || "pt", full_name: nome, sem_email: true, ...(semSenha ? { sem_senha: true } : {}) } });
      if (error || !nu?.user) { await devolve(t); return json({ erro: erroConta(error) }, 400); }
      const { error: ce } = await db.from("clientes").insert({ user_id: nu.user.id, nome, cpf, whatsapp, nascimento: nasc || null, whatsapp_ok_em: new Date().toISOString() });
      if (ce) {
        await db.auth.admin.deleteUser(nu.user.id); await devolve(t);
        return json({ erro: ce.code === "23505" ? (/whatsapp/i.test(ce.message) ? "tel_ja" : "cpf_ja") : /check|cpf/i.test(ce.message) ? "cpf" : "dados" }, 400);
      }
      return json(await sessao(email, senha));
    }

    // reserva pelo site (revisão 26/12): quem já tem conta criada sem senha (só nome + WhatsApp) entra pelo código do WhatsApp, sem tela de senha.
    // Mesma regra da troca de senha (código "senha", conta de cliente com WhatsApp confirmado, nunca conta da equipe), mas sem mudar a senha.
    if (b.acao === "entrar") {
      const e = await confere(t, b.codigo, "senha"); if (e) return json({ erro: e }, e === "tentativas" ? 429 : 400);
      const a = (await contas(t)).find(x => x.cliente && x.wa_ok);
      if (!a || await daEquipe(a.user_id)) return json({ erro: "sem_conta" });
      const u = (await db.auth.admin.getUserById(a.user_id)).data.user;
      if (!u?.email || !u.email_confirmed_at) return json({ erro: "sem_conta" }); // e-mail ainda sem confirmar: segue pela senha / troca de senha
      const { data: lk, error: le } = await db.auth.admin.generateLink({ type: "magiclink", email: u.email });
      if (le || !lk?.properties?.hashed_token) { console.error("entrar link", le?.message); await devolve(t); return json({ erro: "falhou" }, 500); }
      const r = await fetch(`${URL_SB}/auth/v1/verify`, { method: "POST", headers: { apikey: ANON, "content-type": "application/json" }, body: JSON.stringify({ type: "magiclink", token_hash: lk.properties.hashed_token }) });
      return json(await r.json().catch(() => ({ erro: "falhou" })));
    }

    if (b.acao === "trocar") {
      const senha = String(b.senha || "");
      if (senha.length < 6) return json({ erro: "dados" }, 400);
      const e = await confere(t, b.codigo, "senha"); if (e) return json({ erro: e }, e === "tentativas" ? 429 : 400);
      const a = (await contas(t)).find(x => x.cliente && x.wa_ok);
      if (!a || await daEquipe(a.user_id)) return json({ erro: "sem_conta" });
      const { data: u, error: ue } = await db.auth.admin.updateUserById(a.user_id, { password: senha, user_metadata: { sem_senha: null }, ...((await db.auth.admin.getUserById(a.user_id)).data.user?.email_confirmed_at ? {} : { email: `wa${t}${SEM}`, email_confirm: true, user_metadata: { email_pendente: null, sem_senha: null } }) });
      if (ue || !u?.user) { await devolve(t); return json({ erro: erroConta(ue) }, 400); }
      return json(await sessao(u.user.email || "", senha));
    }
    return json({ erro: "acao" }, 400);
  } catch (e) {
    console.error(e);
    return json({ erro: "falhou" }, 500);
  }
});
