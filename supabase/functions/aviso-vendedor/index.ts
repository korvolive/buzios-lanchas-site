// Búzios Lanchas: avisa o vendedor (celular, e-mail e, pela VPS, WhatsApp) quando o cliente dele paga o sinal (venda confirmada).
// O aviso de quando o cliente só pede está desligado (PEDIDO_AVISA, Rodrigo 2026-12-29).
// POST { id: <pedido> }  (o próprio cliente, logo depois de pedir; uma vez por pedido: pedidos.vendedor_avisado_em)
// POST { tipo: "sinal", id }  (operador ou administrador, pelo aviso-sinal): o cliente pagou o sinal, venda confirmada (uma vez por pedido)
// POST { tipo: "pago", id }  (administrador, depois de pagar a comissão, manual ou pelo Asaas): o vendedor fica sabendo que recebeu
// O vendedor recebe só o primeiro nome do cliente, sem telefone. Celular: chaves e inscrições do notificar (push_config, push_subs).
// E-mail: mesmo jeito do notificar (modelo "Magic Link" com user_metadata.msg).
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
const CORS = { "access-control-allow-origin": "*", "access-control-allow-headers": "authorization, apikey, content-type, x-client-info", "access-control-allow-methods": "POST, OPTIONS" };
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...CORS, "content-type": "application/json" } });
const dataBR = (d: string) => d.split("-").reverse().join("/");
// horário combinado (hora_ini/hora_fim do pedido) vale sobre o padrão do período (revisão 2026-11-22)
const hmTxt = (x: string, l: string) => { const [h, m] = String(x).slice(0, 5).split(":"); return l === "en" ? `${+h}:${m}` : `${+h}h${m === "00" ? "" : m}`; };
const slotTxt = (l: string, p: any): string => /^\d{1,2}:\d{2}/.test(p.hora_ini || "") && /^\d{1,2}:\d{2}/.test(p.hora_fim || "")
  ? `${hmTxt(p.hora_ini, l)} ${l === "pt" ? "às" : l === "es" ? "a" : "to"} ${hmTxt(p.hora_fim, l)}` : (SLOT[l]?.[p.horario] || p.horario);
const SLOT: Record<string, Record<string, string>> = {
  pt: { manha: "10h às 14h", tarde: "14h às 18h", dia: "10h às 17h", noite: "noite" },
  en: { manha: "10am to 2pm", tarde: "2pm to 6pm", dia: "10am to 5pm", noite: "night" },
  es: { manha: "10h a 14h", tarde: "14h a 18h", dia: "10h a 17h", noite: "noche" },
};
const PUSH: Record<string, (p: any) => { title: string; body: string }> = {
  pt: p => ({ title: "Pedido pelo seu link", body: `${p.lancha} · ${dataBR(p.data)} · ${slotTxt("pt", p)} · ${p.pessoas} pessoas. Comissão só depois do passeio concluído.` }),
  en: p => ({ title: "Request through your link", body: `${p.lancha} · ${dataBR(p.data)} · ${slotTxt("en", p)} · ${p.pessoas} people. Commission only after the tour is completed.` }),
  es: p => ({ title: "Pedido por tu link", body: `${p.lancha} · ${dataBR(p.data)} · ${slotTxt("es", p)} · ${p.pessoas} personas. Comisión solo después del paseo concluido.` }),
};
const MAIL: Record<string, (p: any) => any> = {
  pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `Um cliente pediu um passeio pelo seu link: ${p.lancha}.`, linhas: [`Cliente: ${p.cliente}`, `Data: ${dataBR(p.data)}`, `Horário: ${slotTxt("pt", p)}`, `Pessoas: ${p.pessoas}`, ...(p.comissao ? [`Sua comissão: ${p.comissao}`] : [])], nota: "A Búzios Lanchas confirma o passeio com o cliente. Você recebe a sua comissão só depois que o passeio acontecer e terminar bem. Se for cancelado, não tem comissão. Acompanhe em Minhas vendas, no app.", botao: "Abrir o app" }),
  en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `A client requested a tour through your link: ${p.lancha}.`, linhas: [`Client: ${p.cliente}`, `Date: ${dataBR(p.data)}`, `Time: ${slotTxt("en", p)}`, `People: ${p.pessoas}`, ...(p.comissao ? [`Your commission: ${p.comissao}`] : [])], nota: "Búzios Lanchas confirms the tour with the client. You get your commission only after the tour has happened and ended well. If it is cancelled, there is no commission. Follow it in My sales, in the app.", botao: "Open the app" }),
  es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Un cliente pidió un paseo por tu link: ${p.lancha}.`, linhas: [`Cliente: ${p.cliente}`, `Fecha: ${dataBR(p.data)}`, `Horario: ${slotTxt("es", p)}`, `Personas: ${p.pessoas}`, ...(p.comissao ? [`Tu comisión: ${p.comissao}`] : [])], nota: "Búzios Lanchas confirma el paseo con el cliente. Recibes tu comisión solo después de que el paseo se realice y termine bien. Si se cancela, no hay comisión. Síguelo en Mis ventas, en la app.", botao: "Abrir la app" }),
};

const PUSH_PAGO: Record<string, (p: any) => { title: string; body: string }> = {
  pt: p => ({ title: "Comissão paga 💰", body: `${p.comissao} · ${p.lancha} · ${dataBR(p.data)}. Veja o comprovante em Minhas vendas.` }),
  en: p => ({ title: "Commission paid 💰", body: `${p.comissao} · ${p.lancha} · ${dataBR(p.data)}. See the receipt in My sales.` }),
  es: p => ({ title: "Comisión pagada 💰", body: `${p.comissao} · ${p.lancha} · ${dataBR(p.data)}. Mira el comprobante en Mis ventas.` }),
};
const MAIL_PAGO: Record<string, (p: any) => any> = {
  pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `A Búzios Lanchas pagou a sua comissão do passeio na ${p.lancha}.`, linhas: [`Valor: ${p.comissao}`, `Passeio: ${dataBR(p.data)} · ${slotTxt("pt", p)}`, `Forma: ${p.forma === "asaas" ? "transferência para a sua conta Asaas" : "Pix"}`], nota: "O comprovante fica em Minhas vendas, no app, junto do passeio.", botao: "Abrir o app" }),
  en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `Búzios Lanchas paid your commission for the tour on ${p.lancha}.`, linhas: [`Amount: ${p.comissao}`, `Tour: ${dataBR(p.data)} · ${slotTxt("en", p)}`, `Method: ${p.forma === "asaas" ? "transfer to your Asaas account" : "Pix"}`], nota: "The receipt is in My sales, in the app, next to the tour.", botao: "Open the app" }),
  es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Búzios Lanchas pagó tu comisión del paseo en ${p.lancha}.`, linhas: [`Valor: ${p.comissao}`, `Paseo: ${dataBR(p.data)} · ${slotTxt("es", p)}`, `Forma: ${p.forma === "asaas" ? "transferencia a tu cuenta Asaas" : "Pix"}`], nota: "El comprobante está en Mis ventas, en la app, junto al paseo.", botao: "Abrir la app" }),
};
// sinal pago (Rodrigo 2026-12-29: "só pra ela saber que ela conseguiu efetuar uma venda"): uma vez por pedido, chamado pelo aviso-sinal
const PUSH_SINAL: Record<string, (p: any) => { title: string; body: string }> = {
  pt: p => ({ title: "Venda confirmada 🎉", body: `${p.cliente ? p.cliente + " pagou o sinal" : "O cliente pagou o sinal"}: ${p.lancha} · ${dataBR(p.data)} · ${slotTxt("pt", p)}.${p.comissao ? ` Sua comissão: ${p.comissao}, ${p.semConta ? "para receber, conclua sua conta de recebimento no app (aba Vendas)" : `disponível em ${dataBR(p.data)}, logo depois que o passeio terminar`}.` : ""}` }),
  en: p => ({ title: "Sale confirmed 🎉", body: `${p.cliente ? p.cliente + " paid the deposit" : "The client paid the deposit"}: ${p.lancha} · ${dataBR(p.data)} · ${slotTxt("en", p)}.${p.comissao ? ` Your commission: ${p.comissao}, ${p.semConta ? "to receive it, finish your payout account in the app (Sales tab)" : `available on ${dataBR(p.data)}, right after the tour ends`}.` : ""}` }),
  es: p => ({ title: "Venta confirmada 🎉", body: `${p.cliente ? p.cliente + " pagó la seña" : "El cliente pagó la seña"}: ${p.lancha} · ${dataBR(p.data)} · ${slotTxt("es", p)}.${p.comissao ? ` Tu comisión: ${p.comissao}, ${p.semConta ? "para recibirla, completa tu cuenta de cobro en la app (pestaña Ventas)" : `disponible el ${dataBR(p.data)}, apenas termine el paseo`}.` : ""}` }),
};
const MAIL_SINAL: Record<string, (p: any) => any> = {
  pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `Venda confirmada: o cliente pagou o sinal do passeio na ${p.lancha}.`, linhas: [...(p.cliente ? [`Cliente: ${p.cliente}`] : []), `Data: ${dataBR(p.data)}`, `Horário: ${slotTxt("pt", p)}`, ...(p.pessoas ? [`Pessoas: ${p.pessoas}`] : []), ...(p.comissao ? [`Sua comissão: ${p.comissao}`] : [])], nota: `${p.semConta ? `Para receber a comissão, conclua a sua conta de recebimento no app (aba Vendas, "Receber comissões pelo Asaas"). Com a conta pronta, ela fica disponível em ${dataBR(p.data)}, logo depois que o passeio terminar.` : `A comissão fica disponível em ${dataBR(p.data)}, logo depois que o passeio terminar.`} Você acompanha em Minhas vendas, no app.`, botao: "Abrir Minhas vendas" }),
  en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `Sale confirmed: the client paid the deposit for the tour on ${p.lancha}.`, linhas: [...(p.cliente ? [`Client: ${p.cliente}`] : []), `Date: ${dataBR(p.data)}`, `Time: ${slotTxt("en", p)}`, ...(p.pessoas ? [`People: ${p.pessoas}`] : []), ...(p.comissao ? [`Your commission: ${p.comissao}`] : [])], nota: `${p.semConta ? `To receive the commission, finish your payout account in the app (Sales tab, "Get your commissions through Asaas"). Once it is ready, it becomes available on ${dataBR(p.data)}, right after the tour ends.` : `The commission becomes available on ${dataBR(p.data)}, right after the tour ends.`} Follow it in My sales, in the app.`, botao: "Open My sales" }),
  es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Venta confirmada: el cliente pagó la seña del paseo en ${p.lancha}.`, linhas: [...(p.cliente ? [`Cliente: ${p.cliente}`] : []), `Fecha: ${dataBR(p.data)}`, `Horario: ${slotTxt("es", p)}`, ...(p.pessoas ? [`Personas: ${p.pessoas}`] : []), ...(p.comissao ? [`Tu comisión: ${p.comissao}`] : [])], nota: `${p.semConta ? `Para recibir la comisión, completa tu cuenta de cobro en la app (pestaña Ventas, "Recibir comisiones por Asaas"). Con la cuenta lista, queda disponible el ${dataBR(p.data)}, apenas termine el paseo.` : `La comisión queda disponible el ${dataBR(p.data)}, apenas termine el paseo.`} La sigues en Mis ventas, en la app.`, botao: "Abrir Mis ventas" }),
};
const ASSUNTO_SINAL = (p: any) => ({ pt: `Venda confirmada: ${p.lancha} · ${dataBR(p.data)}`, en: `Sale confirmed: ${p.lancha} · ${dataBR(p.data)}`, es: `Venta confirmada: ${p.lancha} · ${dataBR(p.data)}` });
const PEDIDO_AVISA = false;
const ASSUNTO = (p: any) => ({ pt: `Pedido pelo seu link: ${p.lancha} · ${dataBR(p.data)}`, en: `Booking through your link: ${p.lancha} · ${dataBR(p.data)}`, es: `Pedido por tu enlace: ${p.lancha} · ${dataBR(p.data)}` }); // assunto com o motivo (Rodrigo 2026-10-22)
const ASSUNTO_PAGO = (p: any) => ({ pt: `Comissão paga: ${p.comissao} · ${p.lancha}`, en: `Commission paid: ${p.comissao} · ${p.lancha}`, es: `Comisión pagada: ${p.comissao} · ${p.lancha}` });

async function push(uid: string, p: any, txt = PUSH, tag = `venda-${p.id}`) {
  const { data: k } = await db.from("push_config").select("publica, privada").eq("id", 1).maybeSingle();
  if (!k) return 0;
  webpush.setVapidDetails("mailto:korvolive@gmail.com", k.publica, k.privada);
  const { data: subs } = await db.from("push_subs").select("endpoint, p256dh, auth, lang").eq("user_id", uid);
  let n = 0;
  await Promise.all((subs || []).map(async s => {
    try {
      await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, JSON.stringify({ ...(txt[s.lang] || txt.pt)(p), url: "/login/", tag }), { TTL: 86400, urgency: "high" });
      n++;
    } catch (e: any) {
      console.error("push falhou", e?.statusCode);
      if (e?.statusCode === 404 || e?.statusCode === 410) await db.from("push_subs").delete().eq("endpoint", s.endpoint);
    }
  }));
  return n;
}

async function email(uid: string, p: any, txt = MAIL, assuntos = ASSUNTO) {
  const { data } = await db.auth.admin.getUserById(uid);
  const u = data?.user;
  if (!u?.email || !u.email_confirmed_at || /@sem-email\.lanchaembuzios\.com\.br$/.test(u.email)) return false; // conta só com WhatsApp: sem e-mail de verdade
  const meta = { ...(u.user_metadata || {}) };
  const lang = ["pt", "en", "es"].includes(meta.lang) ? meta.lang : "pt";
  const msg = { lang, ...txt[lang]({ ...p, primeiro: String(p.nomeVend || meta.nome || meta.full_name || "").trim().split(" ")[0] || "" }) };
  msg.oi = msg.oi.replace(/, !$/, "!");
  const assunto = (assuntos(p) as Record<string, string>)[lang];
  await db.auth.admin.updateUserById(u.id, { user_metadata: { ...meta, msg, assunto } });
  const { error } = await db.auth.signInWithOtp({ email: u.email, options: { shouldCreateUser: false, emailRedirectTo: "https://www.lanchaembuzios.com.br/login/" } });
  await db.auth.admin.updateUserById(u.id, { user_metadata: { ...meta, msg: null, assunto: null } });
  if (error) { console.error("email", error.message); return false; }
  return true;
}

Deno.serve(async req => {
  if (req.method === "OPTIONS") return new Response(null, { headers: CORS });
  try {
    const token = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
    const { data: u } = await db.auth.getUser(token);
    const uid = u?.user?.id;
    if (!uid) return json({ erro: "login" }, 401);
    const { id, tipo } = await req.json().catch(() => ({}));
    if (tipo === "pago") {
      if (!(await db.from("admins").select("user_id").eq("user_id", uid).maybeSingle()).data) return json({ erro: "admin" }, 403);
      const { data: p } = await db.from("pedidos").select("id, lancha, data, horario, hora_ini, hora_fim, vendedor, preco_base, preco_cliente, comissao_paga, comissao_comprovante").eq("id", id).maybeSingle();
      if (!p?.vendedor || !p.comissao_paga) return json({ enviados: 0 });
      const lancha = (await db.from("lanchas").select("nome").eq("slug", p.lancha).maybeSingle()).data?.nome || p.lancha;
      const com = Math.max((p.preco_cliente || 0) - (p.preco_base || 0), 0);
      const dados = { ...p, lancha, comissao: "R$ " + com.toLocaleString("pt-BR", { minimumFractionDigits: com % 1 ? 2 : 0 }), forma: /^asaas:/.test(p.comissao_comprovante || "") ? "asaas" : "pix" };
      // pago pelo Asaas: o push "Transferência recebida" sai da função asaas quando o dinheiro aparece no extrato (Rodrigo 2026-11-17); aqui só o e-mail
      const enviados = dados.forma === "asaas" ? 0 : await push(p.vendedor, dados, PUSH_PAGO, `pago-${p.id}`);
      const mail = await email(p.vendedor, dados, MAIL_PAGO, ASSUNTO_PAGO).catch(e => (console.error(e), false));
      return json({ enviados, email: mail });
    }
    if (tipo === "sinal") {
      // administrador ou operador (a VPS chama o aviso-sinal com a sessão do operador, e ele chama aqui)
      const adm = !!(await db.from("admins").select("user_id").eq("user_id", uid).maybeSingle()).data;
      const op = (await db.from("papeis_painel").select("papel").eq("user_id", uid).maybeSingle()).data?.papel === "operador";
      if (!adm && !op) return json({ erro: "sem acesso" }, 403);
      const { data: p } = await db.from("pedidos").select("id, cliente, lancha, data, horario, hora_ini, hora_fim, pessoas, bloqueio_id, vendedor, preco_base, preco_cliente").eq("id", id).maybeSingle();
      if (!p) return json({ enviados: 0 });
      // vendedor do pedido ou da venda gravada na reserva (pedido lançado pelo Lucas ou pelo painel com a ref; caso Guadalupe 29/12/2026)
      const vm = p.bloqueio_id ? (await db.from("vendas_manuais").select("vendedor, comissao").eq("bloqueio_id", p.bloqueio_id).maybeSingle()).data : null;
      const vend = p.vendedor || vm?.vendedor;
      if (!vend) return json({ enviados: 0 });
      // uma vez só por pedido
      const ja = (await db.from("auditoria").select("id").eq("tabela", "pedidos").eq("operacao", "AVISO_SINAL_VENDEDOR").eq("registro", String(p.id)).limit(1)).data;
      if (ja?.length) return json({ enviados: 0, repetido: true });
      await db.from("auditoria").insert({ tabela: "pedidos", operacao: "AVISO_SINAL_VENDEDOR", registro: String(p.id), quem: uid, depois: { pedido: p.id, vendedor: vend } });
      const an = p.bloqueio_id ? (await db.from("anotacoes").select("cliente, pessoas, hora_ini, hora_fim").eq("bloqueio_id", p.bloqueio_id).maybeSingle()).data : null;
      const lancha = (await db.from("lanchas").select("nome").eq("slug", p.lancha).maybeSingle()).data?.nome || p.lancha;
      const cli = String((await db.from("clientes").select("nome").eq("user_id", p.cliente).maybeSingle()).data?.nome || an?.cliente || "").trim().split(" ")[0];
      const com = +vm?.comissao > 0 ? +vm!.comissao : Math.max((p.preco_cliente || 0) - (p.preco_base || 0), 0);
      const dados = { ...p, hora_ini: an?.hora_ini || p.hora_ini, hora_fim: an?.hora_fim || p.hora_fim, pessoas: an?.pessoas || p.pessoas, lancha, cliente: cli, comissao: com > 0 ? "R$ " + com.toLocaleString("pt-BR", { minimumFractionDigits: com % 1 ? 2 : 0 }) : "" };
      // Rodrigo 2026-12-29: vendedor com comissão a receber e sem conta Asaas aprovada -> libera o cartão da conta no app (aviso_asaas)
      // e o próprio aviso de venda pede para concluir (uma vez por pedido, junto deste aviso; sem mensagem extra)
      const contaOk = !!(await db.from("asaas_contas").select("aprovada_em").eq("user_id", vend).not("aprovada_em", "is", null).maybeSingle()).data;
      if (!contaOk && com > 0) await db.from("vendedores").update({ aviso_asaas: true }).eq("user_id", vend);
      Object.assign(dados, { semConta: !contaOk && com > 0 });
      const enviados = await push(vend, dados, PUSH_SINAL, `sinal-${p.id}`);
      const mail = await email(vend, dados, MAIL_SINAL, ASSUNTO_SINAL).catch(e => (console.error(e), false));
      // WhatsApp (Rodrigo 2026-12-29): a VPS manda pelo número oficial com este texto (fora das 24 h, pelo modelo de utilidade venda_confirmada)
      const vc = (await db.from("clientes").select("nome, whatsapp").eq("user_id", vend).maybeSingle()).data;
      const vu = (await db.auth.admin.getUserById(vend)).data?.user;
      const vl = ["pt", "en", "es"].includes(vu?.user_metadata?.lang) ? vu!.user_metadata.lang : "pt";
      const vn = String(vc?.nome || vu?.user_metadata?.nome || "").trim().split(" ")[0];
      const WA: Record<string, string> = {
        pt: `Olá${vn ? ", " + vn : ""}! Venda confirmada: ${cli || "o cliente"} pagou o sinal do passeio na ${lancha}, em ${dataBR(p.data)}, ${slotTxt("pt", dados)}.${dados.comissao ? ` Sua comissão é de ${dados.comissao}. ${dados.semConta ? `Para receber, conclua a sua conta de recebimento no app (aba Vendas, "Receber comissões pelo Asaas"). Com a conta pronta, ela fica disponível em ${dataBR(p.data)}, logo depois que o passeio terminar.` : `Ela fica disponível em ${dataBR(p.data)}, logo depois que o passeio terminar.`}` : ""} Você acompanha tudo em Minhas vendas, no app.`,
        en: `Hi${vn ? " " + vn : ""}! Sale confirmed: ${cli || "the client"} paid the deposit for the tour on ${lancha}, on ${dataBR(p.data)}, ${slotTxt("en", dados)}.${dados.comissao ? ` Your commission is ${dados.comissao}. ${dados.semConta ? `To receive it, finish your payout account in the app (Sales tab, "Get your commissions through Asaas"). Once it is ready, it becomes available on ${dataBR(p.data)}, right after the tour ends.` : `It becomes available on ${dataBR(p.data)}, right after the tour ends.`}` : ""} You can follow everything in My sales, in the app.`,
        es: `¡Hola${vn ? ", " + vn : ""}! Venta confirmada: ${cli || "el cliente"} pagó la seña del paseo en ${lancha}, el ${dataBR(p.data)}, ${slotTxt("es", dados)}.${dados.comissao ? ` Tu comisión es de ${dados.comissao}. ${dados.semConta ? `Para recibirla, completa tu cuenta de cobro en la app (pestaña Ventas, "Recibir comisiones por Asaas"). Con la cuenta lista, queda disponible el ${dataBR(p.data)}, apenas termine el paseo.` : `Queda disponible el ${dataBR(p.data)}, apenas termine el paseo.`}` : ""} Sigues todo en Mis ventas, en la app.`,
      };
      const whatsapp = vc?.whatsapp ? { tel: String(vc.whatsapp).replace(/\D/g, ""), lang: vl, texto: WA[vl], vars: { nome: vn, cliente: cli, lancha, data: dataBR(p.data), horario: slotTxt(vl, dados), comissao: dados.comissao, disponivel: dados.semConta ? ({ pt: "conclua a sua conta de recebimento no app (aba Vendas) para receber", en: "finish your payout account in the app (Sales tab) to receive it", es: "completa tu cuenta de cobro en la app (pestaña Ventas) para recibirla" } as Record<string, string>)[vl] : dataBR(p.data) + ({ pt: ", logo depois que o passeio terminar", en: ", right after the tour ends", es: ", apenas termine el paseo" } as Record<string, string>)[vl] } } : null;
      return json({ enviados, email: mail, whatsapp });
    }
    const { data: p } = await db.from("pedidos").select("id, cliente, lancha, data, horario, hora_ini, hora_fim, pessoas, criado_em, vendedor, preco_base, preco_cliente, vendedor_avisado_em").eq("id", id).maybeSingle();
    if (!p || p.cliente !== uid) return json({ erro: "pedido não encontrado" }, 404);
    if (!p.vendedor || p.vendedor_avisado_em || Date.now() - Date.parse(p.criado_em) > 10 * 60 * 1000) return json({ enviados: 0 });
    // Rodrigo 2026-12-29: o vendedor não é mais avisado quando o cliente só pede; o aviso sai quando o sinal é pago (tipo "sinal")
    if (!PEDIDO_AVISA) return json({ enviados: 0, motivo: "aviso so no sinal pago" });
    const { data: marcado } = await db.from("pedidos").update({ vendedor_avisado_em: new Date().toISOString() }).eq("id", p.id).is("vendedor_avisado_em", null).select("id");
    if (!marcado?.length) return json({ enviados: 0 });
    const lancha = (await db.from("lanchas").select("nome").eq("slug", p.lancha).maybeSingle()).data?.nome || p.lancha;
    const cli = (await db.from("clientes").select("nome").eq("user_id", uid).maybeSingle()).data?.nome || "";
    const com = Math.max((p.preco_cliente || 0) - (p.preco_base || 0), 0);
    const dados = { ...p, lancha, cliente: String(cli).trim().split(" ")[0], comissao: com ? "R$ " + com.toLocaleString("pt-BR") : "" };
    const enviados = await push(p.vendedor, dados);
    const mail = await email(p.vendedor, dados).catch(e => (console.error(e), false));
    return json({ enviados, email: mail });
  } catch (e) {
    console.error(e);
    return json({ erro: "falhou" }, 500);
  }
});
