// Búzios Lanchas: central de pagamento da reserva (/pagar/), para todos os pedidos do site (Rodrigo, 2026-10-22).
// Brasileiro e pedido de vendedor: só Pix (moeda BRL). Estrangeiro sem vendedor: PayPal (pago na hora, conferido aqui) e também Pix.
// A página mostra as etapas: aguardando pagamento, pagamento recebido (PayPal ou comprovante do Pix) e reserva confirmada (quando o administrador aprova).
// Ao "Liberar pagamento", o app cria a cobrança e o cliente recebe por e-mail (e o administrador manda no WhatsApp) o link /pagar/?p=<pedido>&k=<token>.
// O PayPal é conferido aqui direto com o PayPal; quem aprova a reserva continua sendo o administrador.
// GET  ?p&k                                     dados da cobrança para a página (sem login)
// POST {acao:"link", pid, valor, moeda, email?}  só administrador: cria ou muda a cobrança e manda o e-mail
// POST {acao:"criar", p, k}                       a página: cria a ordem no PayPal
// POST {acao:"capturar", p, k, order}             a página: captura, confere e marca como pago
// POST {acao:"aceite", p, k, l?}                  a página: grava o aceite dos termos do passeio (data, IP, aparelho, nome, CPF, versão)
// POST {acao:"wa", p, k, w}                        a página aberta pelo botão do WhatsApp oficial: confirma o WhatsApp do cliente
// Ao liberar (primeira vez), também manda pelo WhatsApp oficial o modelo de Utilidade pagamento_liberado com o botão
// "Pagar a reserva" (/pagar/?p&k&w). w = wa_provas.token, só foi para aquele número, então tocar confirma o WhatsApp (Rodrigo 2026-10-29).
// Chaves (Edge Functions > Secrets, coladas pelo Rodrigo): PAYPAL_CLIENT_ID, PAYPAL_SECRET e, para testes, PAYPAL_ENV=sandbox.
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
const CORS = { "access-control-allow-origin": "*", "access-control-allow-headers": "authorization, apikey, content-type, x-client-info", "access-control-allow-methods": "GET, POST, OPTIONS" };
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...CORS, "content-type": "application/json" } });
// Segunda etapa da conta de administrador (2026-12-23): com a trava ligada (admin_2fa_cfg), só vale como administrador o login
// confirmado pelo código do e-mail ou pelo aparelho de confiança. A regra mora no banco (admin_passa). O token já foi conferido
// pelo getUser antes; aqui só se lê o session_id de dentro dele.
function sidJwt(tok: string): string | null {
  try { const p = tok.split(".")[1].replace(/-/g, "+").replace(/_/g, "/"); return JSON.parse(atob(p + "=".repeat((4 - (p.length % 4)) % 4))).session_id || null; } catch { return null; }
}
async function ehAdmin(uid: string | null | undefined, tok: string): Promise<boolean> {
  if (!uid) return false;
  const { data, error } = await db.rpc("admin_passa", { u: uid, s: sidJwt(tok) });
  if (!error) return data === true;
  return !!(await db.from("admins").select("user_id").eq("user_id", uid).maybeSingle()).data; // banco sem a função ainda: regra antiga
}
const API = Deno.env.get("PAYPAL_ENV") === "sandbox" ? "https://api-m.sandbox.paypal.com" : "https://api-m.paypal.com";
const SITE = "https://www.lanchaembuzios.com.br";
// versão dos termos do passeio (/termos/, que incluem a /cancelamento/) aceitos na página de pagamento (Rodrigo 2026-11-22).
// Mudou o texto: troque a versão aqui, em TERMO_VERSAO da função asaas e em /pagar/; quem ainda não pagou aceita de novo.
const TERMO_VERSAO = "2026-12-30e"; // e: só proibição da Marinha remarca/reembolsa (vento ou mar mexido não); d: 10 dias, mar ruim com remarcar/crédito 12 meses/devolução; c: 7 dias no lugar de 48h, sem frase de taxa; b: feriados também com 30 dias; 2026-11-23: 30% retido, sem devolução com menos de 48h (30 dias no Réveillon/Carnaval), cancelamento por escrito no WhatsApp. b: 7 dias de arrependimento, depois crédito ou 20% retido; taxa do cartão/PayPal não volta. c: devolução total só com mais de 7 dias para o passeio
const POLITICA_VERSAO = TERMO_VERSAO;
const mascCpf = (c: unknown) => { const d = String(c || "").replace(/\D/g, ""); return d.length === 11 ? `***.${d.slice(3, 6)}.${d.slice(6, 9)}-**` : d.length === 14 ? `${d.slice(0, 2)}.***.***/${d.slice(8, 12)}-**` : null; };
// registro do aceite eletrônico (prova): IP e aparelho de quem marcou, nome e CPF que constam na conta
async function gravarAceite(req: Request, p: any, idioma: unknown) {
  const ip = (req.headers.get("cf-connecting-ip") || (req.headers.get("x-forwarded-for") || "").split(",")[0] || "").trim().slice(0, 64) || null;
  const aparelho = String(req.headers.get("user-agent") || "").slice(0, 300) || null;
  const { data: cl } = await db.from("clientes").select("nome, cpf").eq("user_id", p.cliente).maybeSingle();
  const { data: ac } = await db.from("asaas_clientes").select("cpf").eq("user_id", p.cliente).maybeSingle();
  const cpf = String(ac?.cpf || cl?.cpf || "").replace(/\D/g, "") || null;
  const { error } = await db.from("aceites_termo").insert({ pedido: p.id, versao: TERMO_VERSAO, idioma: ["pt", "en", "es"].includes(String(idioma)) ? idioma : null,
    ip, aparelho, nome: String(cl?.nome || "").trim().slice(0, 120) || null, cpf: cpf && (cpf.length === 11 || cpf.length === 14) ? cpf : null });
  if (error) console.error("aceites_termo", p.id, error.message);
}
const SYM: Record<string, string> = { USD: "US$", EUR: "€", GBP: "£", BRL: "R$" };
const fmt = (m: string, v: number) => `${SYM[m] || m} ${Number(v).toLocaleString(m === "BRL" ? "pt-BR" : "en-US", { minimumFractionDigits: Number.isInteger(+v) ? 0 : 2, maximumFractionDigits: 2 })}`;
const lang = (x: string) => (["pt", "en", "es"].includes(x) ? x : "en");
const dataBR = (d: string) => d.split("-").reverse().join("/");
// como o cliente paga o restante no embarque (Rodrigo 2026-12-07): chave "Aceito cartão no embarque" da lancha; diz só o que é aceito
const FORMA_RESTO: Record<string, [string, string]> = {
  pt: ["em Pix ou dinheiro em espécie", "em Pix, dinheiro ou cartão"],
  en: ["by Pix or in cash (please bring Brazilian reais)", "by Pix, cash or card"],
  es: ["por Pix o en efectivo (trae reales en efectivo)", "por Pix, en efectivo o con tarjeta"],
};
const cartaoEmb = async (slug: string) => !!(await db.from("lanchas").select("cartao_embarque").eq("slug", slug).maybeSingle()).data?.cartao_embarque;
const MAIL: Record<string, any> = {
  pt: { oi: (n: string) => `Olá${n ? ", " + n : ""}!`, texto: (l: string, d: string) => `A lancha ${l} está disponível em ${d}. Para confirmar a sua reserva, pague o sinal pelo PayPal (conta PayPal ou cartão de crédito):`, nota: "O restante é pago na hora do embarque, direto ao responsável pela lancha, {f}.", botao: "Pagar o sinal" },
  en: { oi: (n: string) => `Hi${n ? " " + n : ""}!`, texto: (l: string, d: string) => `The boat ${l} is available on ${d}. To confirm your booking, pay the deposit with PayPal (PayPal account or credit card):`, nota: "The balance is paid at boarding, directly to the boat's crew, {f}.", botao: "Pay the deposit" },
  es: { oi: (n: string) => `¡Hola${n ? " " + n : ""}!`, texto: (l: string, d: string) => `La lancha ${l} está disponible el ${d}. Para confirmar tu reserva, paga la seña con PayPal (cuenta PayPal o tarjeta de crédito):`, nota: "El resto se paga al embarcar, directamente al responsable de la lancha, {f}.", botao: "Pagar la seña" },
};
// pagamento automático confirma a reserva sozinho (Rodrigo, 2026-10-25); ok=false: a data ficou ocupada nesse meio tempo e o administrador resolve
// t: sinal ou valor total (Rodrigo 2026-12-06: o aviso diz a forma de pagamento e o que foi pago)
const PUSH: Record<string, (n: string, v: string, l: string, d: string, ok: boolean, t: string) => { title: string; body: string }> = {
  pt: (n, v, l, d, ok, t) => ok ? { title: "Passeio reservado ✅", body: `${n} pagou ${v} pelo PayPal${t}. ${l}, ${d}: a reserva já está confirmada na agenda.` } : { title: "Sinal pago, mas a data está ocupada ⚠️", body: `${n} pagou ${v} pelo PayPal${t} (${l}, ${d}), mas a lancha já tinha outro passeio. Toque para resolver.` },
  en: (n, v, l, d, ok, t) => ok ? { title: "Tour booked ✅", body: `${n} paid ${v} with PayPal${t}. ${l}, ${d}: the booking is already confirmed in the calendar.` } : { title: "Deposit paid, but the date is taken ⚠️", body: `${n} paid ${v} with PayPal${t} (${l}, ${d}), but the boat already had another tour. Tap to sort it out.` },
  es: (n, v, l, d, ok, t) => ok ? { title: "Paseo reservado ✅", body: `${n} pagó ${v} con PayPal${t}. ${l}, ${d}: la reserva ya está confirmada en la agenda.` } : { title: "Seña pagada, pero la fecha está ocupada ⚠️", body: `${n} pagó ${v} con PayPal${t} (${l}, ${d}), pero la lancha ya tenía otro paseo. Toca para resolverlo.` },
};
// r: quanto falta receber no embarque (null: não dá para saber, não diz)
const TIPO: Record<string, (r: number | null) => string> = {
  pt: r => r == null ? "" : r > 0.005 ? ` (sinal; faltam ${brlv(r)} no embarque)` : " (valor total)",
  en: r => r == null ? "" : r > 0.005 ? ` (deposit; ${brlv(r)} due at boarding)` : " (full amount)",
  es: r => r == null ? "" : r > 0.005 ? ` (seña; faltan ${brlv(r)} en el embarque)` : " (valor total)",
};
// quanto falta receber no embarque: anotação da reserva (valor e sinal), senão o pedido (preço e sinal)
async function restoPedido(pid: number): Promise<number | null> {
  try {
    const { data: p } = await db.from("pedidos").select("bloqueio_id, preco_cliente, sinal_valor").eq("id", pid).maybeSingle();
    if (!p) return null;
    const a = p.bloqueio_id ? (await db.from("anotacoes").select("valor, sinal").eq("bloqueio_id", p.bloqueio_id).maybeSingle()).data : null;
    const aV = +(a?.valor || 0), aS = +(a?.sinal || 0);
    const total = aV > 0 ? aV : +p.preco_cliente || 0, sinal = aS > 0 ? aS : +p.sinal_valor || 0;
    if (!(total > 0) || !(sinal > 0)) return null;
    return Math.max(0, Math.round((total - sinal) * 100) / 100);
  } catch (e) { console.error("restoPedido", e); return null; }
}
// pagamento só até 40 minutos antes do início combinado do passeio (Rodrigo 2026-11-11; era 1 hora antes do horário fixo)
// sem horário combinado: manhã e dia 10h, tarde 14h, noite 22h (virada, 2026-12-20; Brasília, UTC-3); com horário: rpc inicio_combinado (pedido.hora_ini ou anotacoes.hora_ini)
const INICIO: Record<string, number> = { manha: 10, dia: 10, tarde: 14, noite: 22 };
const ANTES_MS = 40 * 6e4;
const tarde = (d: string, h: string) => Date.parse(`${d}T${String(INICIO[h] ?? 10).padStart(2, "0")}:00:00-03:00`) - ANTES_MS <= Date.now();
// PayPal (Rodrigo 2026-11-14; 3 dias desde 2026-11-17): na Miss Bardot sempre; nas outras lanchas só com 3 dias ou mais (os donos querem receber antes do passeio),
// com menos de 3 dias o cliente paga só por Pix. Conta de dias igual à do cartaoOk da função asaas (dia de São Paulo).
// pp_excecao: liberação manual por pedido (ex. Pix do cliente estrangeiro recusado no Mercado Pago, 2026-11-19).
const ppPrazo = (p: { lancha: string; data: string; pp_excecao?: boolean }) => p.lancha === "miss-bardot" || !!p.pp_excecao ||
  (Date.parse(`${p.data}T00:00:00Z`) - Date.parse(new Date(Date.now() - 3 * 36e5).toISOString().slice(0, 10) + "T00:00:00Z")) / 864e5 >= 3;
async function tardeCombinado(p: any) {
  const { data, error } = await db.rpc("inicio_combinado", { d: p.data, h: p.horario, hi: p.hora_ini ?? null, bid: p.bloqueio_id ?? null });
  if (error || !data) return tarde(p.data, p.horario);
  // ordem direta do Rodrigo (01/12/2026): passeio lançado em cima da hora por ordem dele aceita pagamento até o início
  let antes = ANTES_MS;
  if (p.bloqueio_id) { const { data: ordem } = await db.rpc("ordem_rodrigo_bloqueio", { bid: p.bloqueio_id }); if (ordem === true) antes = 0; }
  return Date.parse(String(data).slice(0, 19) + "-03:00") - antes <= Date.now();
}
// mesma confirmação da função asaas: passeio na agenda + os avisos do botão Aprovar
async function confirmarSozinho(pid: number) {
  const { data, error } = await db.rpc("confirmar_pago", { pid });
  if (error) { console.error("confirmar_pago", error.message); return false; }
  if (!data?.ok) { if (!data?.ja) console.error("confirmar_pago", JSON.stringify(data)); return !!data?.ja; }
  const srk = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, base = Deno.env.get("SUPABASE_URL") + "/functions/v1/";
  const chama = (fn: string, b: unknown) => fetch(base + fn, { method: "POST", headers: { authorization: "Bearer " + srk, apikey: srk, "content-type": "application/json" }, body: JSON.stringify(b) })
    .then(async r => { if (!r.ok) console.error(fn, r.status, (await r.text()).slice(0, 300)); }).catch(e => console.error(fn, e));
  await chama("notificar", { tipo: "aprovado", id: data.bloqueio });
  await chama("pedido-indisponivel", { pid });
  return true;
}

async function token() {
  const id = Deno.env.get("PAYPAL_CLIENT_ID"), sec = Deno.env.get("PAYPAL_SECRET");
  if (!id || !sec) throw new Error("sem_chaves");
  const a = await fetch(API + "/v1/oauth2/token", { method: "POST", headers: { authorization: "Basic " + btoa(`${id}:${sec}`), "content-type": "application/x-www-form-urlencoded" }, body: "grant_type=client_credentials" });
  if (!a.ok) { console.error("paypal token", a.status, (await a.text()).slice(0, 300)); throw new Error("chaves"); }
  return (await a.json()).access_token as string;
}
async function pp(path: string, body?: unknown, method = "POST") {
  const r = await fetch(API + path, { method, headers: { authorization: `Bearer ${await token()}`, "content-type": "application/json", prefer: "return=representation" }, body: body === undefined ? undefined : JSON.stringify(body) });
  const t = await r.text(); let j: any = {}; try { j = JSON.parse(t); } catch (_) { /* vazio */ }
  if (!r.ok) { console.error("paypal", path, r.status, t.slice(0, 800)); throw new Error(j?.details?.[0]?.issue || j?.name || `paypal ${r.status}`); }
  return j;
}

// a lancha ainda está livre para este pedido? (Rodrigo 2026-10-22: quem pagar primeiro fica com a lancha, o outro não consegue pagar)
// rpc pp_vaga: "ocupada" (agenda, pedido aprovado, outro cliente pagou ou mandou comprovante), "pagando" (outro está no PayPal agora, 10 min) ou "livre";
// segurar = marca que este cliente está pagando. Se a consulta falhar, deixa pagar (o administrador ainda aprova cada reserva).
async function vaga(pid: number, segurar = false) {
  const { data, error } = await db.rpc("pp_vaga", { pid, segurar });
  if (error) { console.error("pp_vaga", error.message); return "livre"; }
  return String(data || "livre");
}

// pedido + cobrança, conferindo o token do link
// Cliente estrangeiro com central em reais (criada pelo convite direto/ativar conta, que sempre gravam BRL): a página
// não mostrava PayPal nem cartão internacional, embora a mensagem do link prometesse (caso 17/11, cliente +44, pedido 75).
// Ao abrir a página, converte para a moeda do país do cliente, igual à central-auto. Só sem vendedor, pendente, nada pago,
// sem ordem PayPal e sem comprovante. Desliga com o segredo CENTRAL_MOEDA_OFF=1.
const COB_EUR = new Set(["49", "33", "39", "351", "31", "32", "43", "353", "30", "358", "352", "356", "357", "386", "421", "372", "371", "370", "385"]);
const PAIS_DDI: Record<string, string> = { BR: "55", AR: "54", CL: "56", UY: "598", PY: "595", CO: "57", PE: "51", MX: "52", US: "1", CA: "1", PT: "351", ES: "34", FR: "33", IT: "39", DE: "49", GB: "44", IE: "353", NL: "31", BE: "32", CH: "41", AU: "61" };
// DDI do cliente (29/12/2026, revisão do caso Guadalupe): o telefone vale antes do país (o país do site é chute pelo fuso) e é lido com ou sem espaço depois do DDI
const DDIS = new Set([...Object.values(PAIS_DDI), "591", "593", "58", "506", "507", "52", "7", "30", "36", "40", "43", "45", "46", "47", "48", "420", "27", "64", "81", "82", "86", "91", "971", "972"]);
const ddiCliente = (pais: unknown, w: unknown) => {
  const s = String(w || "").trim(), m = s.match(/^\+(\d{1,3})[\s\-(]/);
  if (m) return m[1];
  const d = s.startsWith("+") ? s.replace(/\D/g, "") : "";
  if (d) for (const n of [1, 2, 3]) if (DDIS.has(d.slice(0, n))) return d.slice(0, n);
  return PAIS_DDI[String(pais || "")] || (s && !s.startsWith("+") ? "55" : "");
};
// Pix no topo só para quem conhece Pix (Rodrigo 2026-11-17): América Latina (argentino paga pelo Mercado Pago, chileno etc.);
// americano, europeu e outros veem o Pix por último, depois do cartão e do PayPal
const DDI_LATAM = new Set(["54", "56", "598", "595", "57", "51", "52", "591", "593", "58", "506", "507", "502", "503", "504", "505", "53"]);
async function pixTopo(uid: string) {
  const { data: cl } = await db.from("clientes").select("pais, whatsapp").eq("user_id", uid).maybeSingle();
  const w = String(cl?.whatsapp || "").trim();
  const cc = PAIS_DDI[String(cl?.pais || "")] || (w.match(/^\+(\d{1,3})\s/) || [])[1] || "";
  return DDI_LATAM.has(cc) || [...DDI_LATAM].some(d => cc === "" && dig(w).startsWith(d) && w.startsWith("+"));
}
// câmbio do dia + 13%: cobre taxa e conversão do PayPal, quem paga é o cliente (2026-12-10; antes 1.10 aqui e 1.12 no site)
const FX_MARKUP = 1.13;
const niceUp = (x: number) => { const step = x < 100 ? 5 : x < 1000 ? 10 : x < 10000 ? 50 : 10 ** (Math.floor(Math.log10(x)) - 1); return Math.ceil(x / step) * step; };
// deno-lint-ignore no-explicit-any
async function moedaDoCliente(c: any, p: any, g: any[] = []) {
  if (Deno.env.get("CENTRAL_MOEDA_OFF") === "1") return;
  // pedido com vendedor também (caso Guadalupe 29/12/2026: argentina travou no CPF do Pix; pagamento nunca pode travar, Rodrigo 25/12)
  if (c.moeda !== "BRL" || p.status !== "pendente" || c.pago_em || c.order_id || c.captura || p.comprovante_em) return;
  const { data: cl } = await db.from("clientes").select("pais, whatsapp").eq("user_id", p.cliente).maybeSingle();
  const w = String(cl?.whatsapp || "").trim();
  const cc = ddiCliente(cl?.pais, w);
  if (!cc || cc === "55") return;
  if ((await db.from("pagamentos_asaas").select("pedido").eq("pedido", p.id).not("pago_em", "is", null).limit(1).maybeSingle()).data) return;
  const moeda = cc === "34" || COB_EUR.has(cc) ? "EUR" : cc === "44" ? "GBP" : "USD";
  const fx = await fetch(Deno.env.get("SUPABASE_URL") + "/functions/v1/cambio").then(r => r.json()).catch(() => null);
  const r = +fx?.rates?.[moeda.toLowerCase()];
  const brl = g.length ? totalGrupo(g) : +p.sinal_valor + (+p.jetski_valor || 0) + (+p.fotografo_valor || 0) + (+p.pesca_valor || 0) + (+p.barman_valor || 0) + (+p.mercado_valor || 0);
  if (!(r > 0) || !(brl > 0)) return;
  const valor = niceUp(brl * r * FX_MARKUP);
  const { data: up } = await db.from("pagamentos_pp").update({ moeda, valor, atualizado_em: new Date().toISOString() })
    .eq("pedido", p.id).eq("moeda", "BRL").is("pago_em", null).is("order_id", null).select("pedido").maybeSingle();
  if (!up) return;
  await db.from("pedidos").update({ paypal_valor: fmt(moeda, valor) }).eq("id", p.id);
  c.moeda = moeda; c.valor = valor;
  console.log("central em moeda do cliente", p.id, moeda);
}

const COLS_P = "id, cliente, lancha, data, horario, hora_ini, hora_fim, pessoas, status, sinal_valor, jetski_valor, jetski_min, jetski_ini, jetski_cortesia, jetski_solo, jetski_qtd, fotografo, fotografo_valor, foto_uso, pesca_kits, pesca_valor, barman, barman_valor, barman_itens, mercado, mercado_valor, mercado_itens, sinal_liberado_em, comprovante_em, vendedor, bloqueio_id, preco_base, preco_cliente, cupom_valor, politica_aceita_em, politica_versao, prazo_vencido_em, pp_excecao";
const semSenha = async (uid: string | null) => !!uid && (await db.auth.admin.getUserById(uid)).data?.user?.user_metadata?.sem_senha === true;
// criar a senha pelo link de pagamento só vale nas 24 h depois de pago (segurança 23/12): "nao_pago", "ok" ou "passou".
// Reserva confirmada à mão, sem hora de pagamento gravada: conta da última mudança do pedido.
// deno-lint-ignore no-explicit-any
async function senhaJanela(p: any, c: any): Promise<"nao_pago" | "ok" | "passou"> {
  const { data: pa } = await db.from("pagamentos_asaas").select("pago_em").eq("pedido", p.id).not("pago_em", "is", null).order("pago_em", { ascending: false }).limit(1).maybeSingle();
  const ts = [c?.pago_em, p.comprovante_em, pa?.pago_em].filter(Boolean).map((x) => Date.parse(String(x))).filter((x) => x > 0);
  if (!ts.length) {
    if (!(p.status === "aprovado" && p.bloqueio_id)) return "nao_pago";
    const at = Date.parse(String((await db.from("pedidos").select("atualizado_em").eq("id", p.id).maybeSingle()).data?.atualizado_em || ""));
    if (at > 0) ts.push(at); else return "passou";
  }
  return Date.now() - Math.max(...ts) <= 24 * 3600e3 ? "ok" : "passou";
}
async function carregar(pid: number, k: string) {
  if (!pid || !/^[0-9a-f-]{36}$/i.test(String(k || ""))) return null;
  const { data: c } = await db.from("pagamentos_pp").select("*").eq("pedido", pid).eq("token", k).maybeSingle();
  if (!c) return null;
  const { data: p } = await db.from("pedidos").select(COLS_P).eq("id", pid).maybeSingle();
  if (!p) return null;
  // várias lanchas num pagamento só (Rodrigo 2026-11-19): o link de qualquer lancha do grupo abre a reserva principal
  let g = await grupo(p.id);
  let cc = c, pc = p;
  if (g.length > 1) {
    const pr = g.find((m: any) => m.principal);
    if (!pr) return null;
    if (pr.id !== p.id) {
      cc = (await db.from("pagamentos_pp").select("*").eq("pedido", pr.id).maybeSingle()).data;
      pc = (await db.from("pedidos").select(COLS_P).eq("id", pr.id).maybeSingle()).data;
      if (!cc || !pc) return null;
    }
  } else g = [];
  const nomeL = async (slug: string) => (await db.from("lanchas").select("nome").eq("slug", slug).maybeSingle()).data?.nome || slug;
  const lancha = g.length ? (await Promise.all(g.map((m: any) => nomeL(m.lancha)))).join(" + ") : await nomeL(pc.lancha);
  const nome = String((await db.from("clientes").select("nome").eq("user_id", pc.cliente).maybeSingle()).data?.nome || "").trim().split(/\s+/)[0];
  return { c: cc, p: pc, lancha, nome, g };
}
// grupo do pedido (principal primeiro); [] fora de grupo. Erro no banco: para tudo, nunca mostra nem cobra valor errado
async function grupo(pid: number): Promise<any[]> {
  const { data, error } = await db.rpc("pedido_grupo", { pid });
  if (error) { console.error("pedido_grupo", pid, error.message); throw new Error("grupo"); }
  return data || [];
}
const sinalDe = (m: any) => +m.sinal_valor > 0 ? Math.round((+m.sinal_valor + (+m.jetski_valor || 0) + (+m.fotografo_valor || 0) + (+m.pesca_valor || 0) + (+m.barman_valor || 0) + (+m.mercado_valor || 0)) * 100) / 100 : 0;
// grupo: o que o cliente paga agora = soma das lanchas (e jetskis) ainda pendentes
const totalGrupo = (g: any[]) => Math.round(g.filter((m: any) => m.status === "pendente").reduce((a: number, m: any) => a + sinalDe(m), 0) * 100) / 100;
// grupo: a central guarda o total do grupo (em reais ou convertido); lancha nova no grupo muda o total
async function ajustarGrupo(c: any, p: any, g: any[]) {
  if (!g.length || p.status !== "pendente" || c.pago_em || c.order_id || c.captura || p.comprovante_em) return;
  const brl = totalGrupo(g);
  if (!(brl > 0)) return;
  let moeda = String(c.moeda || "BRL"), valor = brl;
  if (moeda !== "BRL") {
    const fx = await fetch(Deno.env.get("SUPABASE_URL") + "/functions/v1/cambio").then(r => r.json()).catch(() => null);
    const r = +fx?.rates?.[moeda.toLowerCase()];
    if (!(r > 0)) return;
    valor = niceUp(brl * r * FX_MARKUP);
  }
  if (Math.abs(+c.valor - valor) < 0.005) return;
  const { data: up } = await db.from("pagamentos_pp").update({ valor, atualizado_em: new Date().toISOString() })
    .eq("pedido", p.id).eq("moeda", moeda).is("pago_em", null).is("order_id", null).is("captura", null).select("pedido").maybeSingle();
  if (!up) return;
  await db.from("pedidos").update({ paypal_valor: fmt(moeda, valor) }).eq("id", p.id);
  c.valor = valor;
}

// revisão 21/12: o cliente abriu a janela do PayPal e fechou sem pagar. A ordem ficava presa na central e escondia para sempre
// fotógrafo, barman e bebidas. Agora os adicionais continuam na página e, quando o cliente muda um deles, a ordem parada é solta
// (a próxima nasce com o valor novo). Ordem já aprovada ou paga no PayPal, ou PayPal sem resposta: não solta (devolve false).
async function soltarOrdem(c: any): Promise<boolean> {
  if (!c.order_id) return true;
  if (c.pago_em || c.captura) return false;
  const ant = await pp(`/v2/checkout/orders/${c.order_id}`, undefined, "GET").catch(() => null);
  if (!ant || !["CREATED", "SAVED", "PAYER_ACTION_REQUIRED", "VOIDED"].includes(String(ant.status))) return false;
  const { data: up } = await db.from("pagamentos_pp").update({ order_id: null, atualizado_em: new Date().toISOString() })
    .eq("pedido", c.pedido).eq("order_id", c.order_id).is("pago_em", null).is("captura", null).select("pedido");
  if (!up?.length) return false;
  c.order_id = null;
  return true;
}

// ===== fotógrafo (Rodrigo 2026-12-09) =====
// a central mostra o fotógrafo do pedido (contato só depois de confirmado) e, antes de pagar, a lista dos livres na data para pôr ou tirar
async function fotoInfo(p: any, c: any, g: any[], vg: string) {
  let fotografo: any = null;
  const confirmada = p.status === "aprovado" && !!p.bloqueio_id;
  if (p.fotografo) {
    // contato (WhatsApp e Instagram) só depois do sinal pago e da reserva confirmada (Rodrigo 2026-12-09)
    const { data: f } = await db.from("fotografos").select("id, nome, foto, qtd_fotos, qtd_videos, drone, prazo, instagram, whatsapp").eq("id", p.fotografo).maybeSingle();
    if (f) fotografo = { id: f.id, nome: f.nome, foto: f.foto, qtd_fotos: f.qtd_fotos, qtd_videos: f.qtd_videos, drone: !!f.drone, prazo: f.prazo, valor: +p.fotografo_valor || 0,
      instagram: confirmada ? f.instagram || null : null, whatsapp: confirmada ? f.whatsapp || null : null };
  }
  const aberto = p.status === "pendente" && !c.pago_em && !c.captura && !p.comprovante_em && !g.length;
  let fotografos: any[] | null = null, foto_lotado = false, foto_cap: number | null = null;
  if (aberto) {
    const { data: L, error } = await db.rpc("fotografos_site", { p_data: p.data });
    if (error) console.error("fotografos_site", error.message);
    fotografos = (Array.isArray(L) ? L : []).filter((x: any) => x.livre || x.id === p.fotografo);
    const { data: cap } = await db.rpc("lancha_capacidade", { p_lancha: p.lancha });
    foto_lotado = !p.fotografo && +cap > 0 && (+p.pessoas || 0) + 1 + (p.barman ? 1 : 0) > +cap; // o barman também ocupa um lugar
    foto_cap = +cap > 0 ? +cap : null; // a página diz "até N pessoas + o fotógrafo" (Rodrigo 2026-12-09: vale para toda lancha)
  }
  return { fotografo, fotografos, foto_lotado, foto_cap, foto_uso: p.fotografo ? p.foto_uso ?? null : null };
}
// põe ou tira o fotógrafo antes de pagar: o banco confere tudo; a central e a cobrança aberta acompanham o valor novo
// uso: true = "pode usar nas redes" (comissão normal), false = "só para mim" (exclusivo, comissão +15); obrigatório ao pôr (Rodrigo 2026-12-09)
async function fotoDefinir(c: any, p: any, g: any[], f: string | null, uso: boolean | null = null): Promise<Response> {
  if (g.length) return json({ erro: "grupo" }, 409);
  if (f !== null && !/^[0-9a-f-]{36}$/i.test(f)) return json({ erro: "fotografo" }, 400);
  const antes = { f: p.fotografo || null, uso: typeof p.foto_uso === "boolean" ? p.foto_uso : null };
  return await extraDefinir(c, p, "fotografo_pedido",
    () => db.rpc("fotografo_pedido", { pid: p.id, p_fotografo: f, p_uso: typeof uso === "boolean" ? uso : null }),
    () => db.rpc("fotografo_pedido", { pid: p.id, p_fotografo: antes.f, p_uso: antes.uso }));
}
// ===== barman (Rodrigo 2026-12-16): igual ao fotógrafo, só pela empresa, só diária completa e com 24 h de antecedência =====
async function barmanInfo(p: any, c: any, g: any[]) {
  let barman: any = null;
  const confirmada = p.status === "aprovado" && !!p.bloqueio_id;
  if (p.barman) {
    const { data: b } = await db.from("barmans").select("id, nome, foto, instagram, whatsapp").eq("id", p.barman).maybeSingle();
    // nome do drink e sabor traduzidos para a página em inglês/espanhol (25/12/2026; sem tradução fica o português)
    const its = Array.isArray(p.barman_itens) ? p.barman_itens : [];
    const txs = [...new Set(its.flatMap((x: any) => [x.kit_nome, x.sabor]).filter((t: any) => typeof t === "string" && t.trim()).map((t: string) => t.trim()))];
    const { data: trs } = txs.length ? await db.from("textos_traduzidos").select("pt, en, es").in("pt", txs) : { data: [] };
    const tr = (t: any, l: string) => (trs || []).find((r: any) => r.pt === String(t || "").trim())?.[l] || null;
    if (b) barman = { id: b.id, nome: b.nome, foto: b.foto, valor: +p.barman_valor || 0,
      itens: its.map((x: any) => ({ id: x.id, nome: x.nome, detalhe: x.detalhe, qtd: x.qtd, valor: x.valor, rende: x.rende, sabor: x.sabor, marca: x.marca, kit_nome: x.kit_nome,
        kit_nome_en: tr(x.kit_nome, "en"), kit_nome_es: tr(x.kit_nome, "es"), sabor_en: tr(x.sabor, "en"), sabor_es: tr(x.sabor, "es") })),
      instagram: confirmada ? b.instagram || null : null, whatsapp: confirmada ? b.whatsapp || null : null };
  }
  const aberto = p.status === "pendente" && !c.pago_em && !c.captura && !p.comprovante_em && !g.length;
  let barmans: any[] | null = null, barman_lotado = false;
  // só diária completa e até 24 h antes (o banco confere de novo ao pôr)
  const ini = Date.parse(`${p.data}T${/^\d{1,2}:\d{2}/.test(String(p.hora_ini || "")) ? String(p.hora_ini).slice(0, 5).padStart(5, "0") : p.horario === "tarde" ? "14:00" : "10:00"}:00-03:00`); // tarde sem hora: 14h, igual ao site (barCedo)
  // 21/12/2026: "só o barman" também no passeio de 4 h (manhã/tarde); kit só na diária (o banco confere em barman_horario_ok)
  if (aberto && ["dia", "manha", "tarde"].includes(p.horario) && ini - Date.now() > 24 * 36e5) {
    const { data: L, error } = await db.rpc("barmans_site", { p_data: p.data, p_lancha: p.lancha }); // só lanchas com barman_ok (2026-12-20: Miss Bardot)
    if (error) console.error("barmans_site", error.message);
    barmans = (Array.isArray(L) ? L : []).filter((x: any) => x.livre || x.id === p.barman);
    const { data: cap } = await db.rpc("lancha_capacidade", { p_lancha: p.lancha });
    barman_lotado = !p.barman && +cap > 0 && (+p.pessoas || 0) + 1 + (p.fotografo ? 1 : 0) > +cap;
  }
  return { barman, barmans, barman_lotado };
}
async function barmanDefinir(c: any, p: any, g: any[], b: string | null, itens: any): Promise<Response> {
  if (g.length) return json({ erro: "grupo" }, 409);
  if (b !== null && !/^[0-9a-f-]{36}$/i.test(b)) return json({ erro: "barman" }, 400);
  const lista = (Array.isArray(itens) ? itens : []).slice(0, 30).map((x: any) => ({ id: Math.trunc(+x?.id || 0), qtd: Math.trunc(+x?.qtd || 0) })).filter((x: any) => x.id > 0 && x.qtd > 0);
  const antes = { b: p.barman || null, itens: (Array.isArray(p.barman_itens) ? p.barman_itens : []).map((x: any) => ({ id: x.id, qtd: x.qtd })) };
  return await extraDefinir(c, p, "barman_pedido",
    () => db.rpc("barman_pedido", { pid: p.id, p_barman: b, p_itens: lista }),
    () => db.rpc("barman_pedido", { pid: p.id, p_barman: antes.b, p_itens: antes.itens }));
}
// ===== bebidas e comidas do mercado parceiro (Rodrigo 2026-12-18, Duo Market): entregue na lancha, fechado até N horas antes =====
async function mercadoInfo(p: any, c: any, g: any[]) {
  let mercado: any = null;
  const confirmada = p.status === "aprovado" && !!p.bloqueio_id;
  if (p.mercado) {
    // contato do mercado (WhatsApp) só depois do sinal pago e da reserva confirmada
    const { data: m } = await db.from("mercados").select("id, nome, foto, instagram, whatsapp").eq("id", p.mercado).maybeSingle();
    if (m) mercado = { id: m.id, nome: m.nome, foto: m.foto, valor: +p.mercado_valor || 0,
      itens: (Array.isArray(p.mercado_itens) ? p.mercado_itens : []).map((x: any) => ({ id: x.id, categoria: x.categoria, nome: x.nome, detalhe: x.detalhe, qtd: x.qtd, pacote: x.pacote, valor: x.valor })),
      instagram: confirmada ? m.instagram || null : null, whatsapp: confirmada ? m.whatsapp || null : null };
  }
  const aberto = p.status === "pendente" && !c.pago_em && !c.captura && !p.comprovante_em && !g.length;
  let mercados: any[] | null = null;
  if (aberto) {
    const { data: L, error } = await db.rpc("mercados_site", { p_data: p.data });
    if (error) console.error("mercados_site", error.message);
    // só mostra se ainda dá tempo de o mercado entregar (o banco confere de novo ao pôr)
    const L2: any[] = [];
    for (const x of (Array.isArray(L) ? L : [])) {
      const { data: t } = await db.rpc("mercado_tarde", { m: x.id, d: p.data, horario: p.horario, hora_ini: p.hora_ini || null });
      if (t === false || x.id === p.mercado) L2.push(x);
    }
    mercados = L2;
  }
  return { mercado, mercados };
}
async function mercadoDefinir(c: any, p: any, g: any[], m: string | null, itens: any): Promise<Response> {
  if (g.length) return json({ erro: "grupo" }, 409);
  if (m !== null && !/^[0-9a-f-]{36}$/i.test(m)) return json({ erro: "mercado" }, 400);
  const lista = (Array.isArray(itens) ? itens : []).slice(0, 60).map((x: any) => ({ id: Math.trunc(+x?.id || 0), qtd: Math.trunc(+x?.qtd || 0) })).filter((x: any) => x.id > 0 && x.qtd > 0 && x.qtd <= 480);
  if (m !== null && !lista.length) return json({ erro: "itens" }, 400);
  const antes = { m: p.mercado || null, itens: (Array.isArray(p.mercado_itens) ? p.mercado_itens : []).map((x: any) => ({ id: x.id, qtd: x.qtd })) };
  return await extraDefinir(c, p, "mercado_pedido",
    () => db.rpc("mercado_pedido", { pid: p.id, p_mercado: m, p_itens: lista }),
    () => db.rpc("mercado_pedido", { pid: p.id, p_mercado: antes.m, p_itens: antes.itens }));
}
// muda um adicional (fotógrafo, barman ou bebidas) antes de pagar: fecha as cobranças abertas, aplica no banco e acompanha a central
async function extraDefinir(c: any, p: any, nome: string, aplicar: () => any, desfazer: () => any): Promise<Response> {
  const srk = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const asaasCancelar = (fechar: boolean) => fetch(Deno.env.get("SUPABASE_URL") + "/functions/v1/asaas", { method: "POST", headers: { authorization: "Bearer " + srk, apikey: srk, "content-type": "application/json" }, body: JSON.stringify({ acao: "cancelar", pid: p.id, fechar }) });
  // revisão 10/12: antes de mudar o valor, fecha AGORA as cobranças abertas do Asaas. Se uma já foi paga (Pix pago e o aviso ainda não chegou)
  // ou não deu para cancelar, recusa: senão o pagamento antigo aprovaria o pedido com o fotógrafo sem ter sido pago.
  const fx0 = await asaasCancelar(true).then(async q => q.ok ? await q.json() : (console.error("asaas fechar", q.status, (await q.text()).slice(0, 300)), null)).catch(e => (console.error("asaas fechar", e), null));
  if (!fx0) return json({ erro: "falhou" }, 409);
  if (+fx0.pagas > 0) return json({ erro: "pago" }, 409);
  if (+fx0.restam > 0) return json({ erro: "falhou" }, 409);
  const { data: r, error } = await aplicar();
  if (error) { console.error(nome, p.id, error.message); return json({ erro: "falhou" }, 500); }
  if (!r?.ok) return json({ erro: r?.erro || "falhou" }, 409);
  const { data: pn } = await db.from("pedidos").select("sinal_valor, jetski_valor, fotografo_valor, pesca_valor, barman_valor, mercado_valor").eq("id", p.id).maybeSingle();
  const brl = sinalDe(pn || {});
  if (brl > 0) {
    let valor = brl;
    const moeda = String(c.moeda || "BRL");
    if (moeda !== "BRL") {
      const fx = await fetch(Deno.env.get("SUPABASE_URL") + "/functions/v1/cambio").then(r => r.json()).catch(() => null);
      const rt = +fx?.rates?.[moeda.toLowerCase()];
      if (rt > 0) valor = niceUp(brl * rt * FX_MARKUP);
      else {
        // revisão 10/12: sem câmbio a cobrança em USD/EUR ficaria com o valor antigo; desfaz a troca e pede para tentar de novo
        const { error: ev } = await desfazer();
        if (ev) console.error(nome + " desfazer", p.id, ev.message);
        return json({ erro: "cambio" }, 503);
      }
    }
    if (valor > 0 && Math.abs(+c.valor - valor) >= 0.005) {
      const { data: up } = await db.from("pagamentos_pp").update({ valor, atualizado_em: new Date().toISOString() })
        .eq("pedido", p.id).is("pago_em", null).is("order_id", null).is("captura", null).select("pedido").maybeSingle();
      if (up) await db.from("pedidos").update({ paypal_valor: fmt(moeda, valor) }).eq("id", p.id);
    }
  }
  // cobrança do Asaas gerada nesse meio tempo com o valor antigo: cancela (a próxima sai com o valor novo)
  await asaasCancelar(false)
    .then(async q => { if (!q.ok) console.error("asaas cancelar", q.status, (await q.text()).slice(0, 300)); }).catch(e => console.error("asaas cancelar", e));
  return json({ ok: true, valor: r.valor ?? null });
}

const MAIL_PIX: Record<string, (l: string, d: string) => string> = {
  pt: (l, d) => `A lancha ${l} está disponível em ${d}. Para confirmar a sua reserva, pague o sinal pela nossa central de pagamento:`,
  en: (l, d) => `The boat ${l} is available on ${d}. To confirm your booking, pay the deposit on our payment page:`,
  es: (l, d) => `La lancha ${l} está disponible el ${d}. Para confirmar tu reserva, paga la seña en nuestra central de pago:`,
};
async function email(uid: string, url: string, lancha: string, dia: string, valor: string, pix = false, cartao = false) {
  const { data } = await db.auth.admin.getUserById(uid);
  const u = data?.user;
  if (!u?.email || !u.email_confirmed_at || /@sem-email\.lanchaembuzios\.com\.br$/.test(u.email)) return false; // conta só com WhatsApp: o link vai pelo WhatsApp
  const meta = { ...(u.user_metadata || {}) };
  const l = lang(meta.lang);
  const primeiro = String(meta.nome || meta.full_name || "").trim().split(" ")[0];
  const M = MAIL[l];
  const msg = { lang: l, oi: M.oi(primeiro), texto: pix ? MAIL_PIX[l](lancha, dataBR(dia)) : M.texto(lancha, dataBR(dia)), linhas: [valor], nota: M.nota.replace("{f}", (FORMA_RESTO[l] || FORMA_RESTO.pt)[cartao ? 1 : 0]), botao: M.botao, url };
  const assunto = { pt: `Pagamento da reserva: ${lancha} · ${dataBR(dia)}`, en: `Booking payment: ${lancha} · ${dataBR(dia)}`, es: `Pago de la reserva: ${lancha} · ${dataBR(dia)}` }[l]; // assunto com o motivo (Rodrigo 2026-10-22)
  await db.auth.admin.updateUserById(u.id, { user_metadata: { ...meta, msg, assunto } });
  const { error } = await db.auth.signInWithOtp({ email: u.email, options: { shouldCreateUser: false, emailRedirectTo: `${SITE}/login/` } });
  await db.auth.admin.updateUserById(u.id, { user_metadata: { ...meta, msg: null, assunto: null } });
  if (error) { console.error("email", error.message); return false; }
  return true;
}

// WhatsApp oficial (mesmo número dos códigos e do aviso de passeio): segredos WA_TOKEN e WA_PHONE_ID; WA_ATIVO=1 liga
const WA_TOKEN = Deno.env.get("WA_TOKEN") || "", WA_PHONE = Deno.env.get("WA_PHONE_ID") || "", WA_ON = Deno.env.get("WA_ATIVO") === "1";
const WA_MODELO = Deno.env.get("WA_MODELO_PAGAMENTO") || "pagamento_liberado";
const WA_LANG: Record<string, string> = { pt: "pt_BR", en: "en", es: "es" };
const ES_DDI = ["34", "51", "52", "53", "54", "56", "57", "58", "502", "503", "504", "505", "506", "507", "591", "593", "595", "598"];
const PT_DDI = ["351", "244", "258", "238", "245", "239", "670"]; /* países de língua portuguesa: mensagem em português (caso Afonso +351, 2026-12-01) */
// DDI do número: "+55 27..." (formato do cadastro) pelo espaço; sem espaço (número da conversa), pelos DDIs de 3 dígitos conhecidos
const ddiDe = (raw: string) => {
  const s = String(raw || "").trim(), m = s.match(/^\+(\d{1,3})\s/);
  if (m) return m[1];
  const d = dig(s), d3 = d.slice(0, 3);
  return [...ES_DDI, ...PT_DDI].includes(d3) && d3.length === 3 ? d3 : d.slice(0, 2);
};
// telefone do passeio (anotação da pré-reserva = número em que a equipe/Lucas fala com o cliente). Vazio se não houver,
// se o passeio é do próprio dono (origem fora), ou se é número interno de cliente sem número (BSUID, começa com 000).
async function telPasseio(pid: number): Promise<string> {
  const bid = (await db.from("pedidos").select("bloqueio_id").eq("id", pid).maybeSingle()).data?.bloqueio_id;
  if (!bid) return "";
  const { data: a } = await db.from("anotacoes").select("telefone, origem").eq("bloqueio_id", bid).maybeSingle();
  const t = String(a?.telefone || "").trim(), d = dig(t);
  if (!a || a.origem === "fora" || d.length < 10 || d.length > 15 || d.startsWith("000")) return "";
  // sem "+" e com 10/11 dígitos = número do Brasil sem DDI (DDD + número): põe o +55 para não ir para outro país
  return !t.startsWith("+") && (d.length === 10 || d.length === 11) ? `+55 ${d}` : t;
}
const dig = (x: unknown) => String(x || "").replace(/\D/g, "");
const MES: Record<string, string[]> = {
  pt: ["janeiro", "fevereiro", "março", "abril", "maio", "junho", "julho", "agosto", "setembro", "outubro", "novembro", "dezembro"],
  en: ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"],
  es: ["enero", "febrero", "marzo", "abril", "mayo", "junio", "julio", "agosto", "septiembre", "octubre", "noviembre", "diciembre"],
};
// Sempre com o ano (Rodrigo 14/12): "21 de março de 2027" / "March 21, 2027" / "21 de marzo de 2027".
const dataLonga = (d: string, l: string) => { const [a, m, dd] = d.split("-").map(Number); const lg = MES[l] ? l : "pt"; return lg === "en" ? `${MES.en[m - 1]} ${dd}, ${a}` : `${dd} de ${MES[lg][m - 1]} de ${a}`; };
const nomeOk = (v: unknown) => { const n = String(v || "").trim().split(/\s+/)[0] || ""; return /^[\p{L}'-]{2,20}$/u.test(n) ? n : "-"; };
// Desde 2026-11-12 (Rodrigo: "passar o aviso de pagamento para o número principal"): sai pelo número principal, o mesmo do Lucas
// (360dialog, segredo D360_API_KEY), com o modelo de Utilidade pre_reserva_v3, que leva o link no texto. O botão antigo do
// pagamento_liberado chegava quebrado (a Meta codificava o "?" e o site dava 404). Sem a chave, usa o caminho antigo (0203).
const D360 = Deno.env.get("D360_API_KEY") || "", D360_MODELO = Deno.env.get("D360_MODELO_PAGAMENTO") || "pre_reserva_v3";
const D360_MODELO_CONTA = Deno.env.get("D360_MODELO_CONTA") || "pagamento_sinal";
const SLOT_H: Record<string, [string, string]> = { manha: ["10", "14"], tarde: ["14", "18"], dia: ["10", "17"], noite: ["22", "5"] }; // virada sem horário = 22h às 5h (2026-12-20)
const hh = (x: unknown) => { const m = String(x || "").match(/^(\d{1,2}):(\d{2})/); return m ? (m[2] === "00" ? `${+m[1]}h` : `${+m[1]}h${m[2]}`) : ""; };
function horaTxt(p: { horario?: string; hora_ini?: string | null; hora_fim?: string | null }, l: string) {
  let a = hh(p.hora_ini), b = hh(p.hora_fim);
  if (!a) { const s = SLOT_H[String(p.horario || "")]; if (s) { a = s[0] + "h"; b = s[1] ? s[1] + "h" : ""; } }
  if (!a) return "-";
  return b ? `${a} ${l === "en" ? "to" : l === "es" ? "a" : "às"} ${b}` : a;
}
// chave também pode ficar na tabela segredos_app (só a chave de serviço lê), gravada pela VPS sem passar por ninguém
async function d360Key() {
  if (D360) return D360;
  const { data } = await db.from("segredos_app").select("valor").eq("nome", "D360_API_KEY").maybeSingle();
  return String(data?.valor || "");
}
const D360_MODELO_V2 = Deno.env.get("D360_MODELO_PAGAMENTO_V2") ?? "pagamento_sinal_v2";
// 2026-12-10: reservas com as mesmas 7 variáveis (Utilidade), usadas só se a Meta reprovar ou pausar a v2
const D360_MODELO_V2_RESERVAS = ["pagamento_sinal_v3", "pagamento_sinal_v4"];
// dono aprovou o pedido em /aprovar/ (Rodrigo 2026-12-22, cliente perguntou "o dono já aprovou?"): o mesmo modelo com
// "O proprietário já aprovou a sua reserva." no começo, mesmas 7 variáveis. Enquanto a Meta não aprovar, a 360dialog recusa e
// segue a v2 de sempre. Miss Bardot/reserva automática e lançamentos sem dono não passam por aqui.
const D360_MODELO_DONO = Deno.env.get("D360_MODELO_PAGAMENTO_DONO") ?? "pagamento_sinal_aprovado";
async function donoAprovou(pid: number, tels: string[] = []) {
  const { data, error } = await db.from("aprovacoes_dono").select("id").eq("pedido_id", pid).eq("resposta", "aprovou").limit(1);
  if (error) { console.error("dono aprovou?", pid, error.message); return false; }
  if (data?.length) return true;
  // consulta do Lucas aprovada pelo dono (Rodrigo 2026-12-27, pedido 441): o aprovar vira a consulta em pré-reserva e pedido
  // na hora, e a linha da aprovação fica só com consulta_id (pedido_id vazio). Acha pela mesma lancha, dia e telefone (8 últimos).
  const fins = [...new Set(tels.map(t => dig(t).slice(-8)).filter(t => t.length === 8))];
  if (!fins.length) return false;
  const { data: pd } = await db.from("pedidos").select("lancha, data").eq("id", pid).maybeSingle();
  if (!pd?.lancha || !pd?.data) return false;
  // Rodrigo 2026-12-28 (Spartana 02/01): o administrador aprovando no painel enquanto o dono ainda não respondeu conta igual
  // (resposta vazia + pré-reserva/pedido já existem); só a recusa do dono fica de fora.
  const { data: ac, error: e2 } = await db.from("aprovacoes_dono").select("id").not("consulta_id", "is", null).or("resposta.is.null,resposta.eq.aprovou")
    .eq("lancha", pd.lancha).eq("data", pd.data).in("tel_fim", fins).limit(1);
  if (e2) { console.error("dono aprovou? consulta", pid, e2.message); return false; }
  return !!ac?.length;
}
const URG: Record<string, Record<number, string> & { pouco: string }> = {
  pt: { 40: "por 40 minutos", 60: "por 1 hora", 120: "por 2 horas", pouco: "por pouco tempo" },
  en: { 40: "for 40 minutes", 60: "for 1 hour", 120: "for 2 hours", pouco: "for a short time only" },
  es: { 40: "por 40 minutos", 60: "por 1 hora", 120: "por 2 horas", pouco: "por poco tiempo" },
};
const FORMA: Record<string, { p: string; pc: string; x: string; xc: string }> = {
  pt: { p: "por Pix", pc: "por Pix ou cartão", x: "por Pix ou PayPal", xc: "por Pix, cartão de crédito internacional ou PayPal" },
  en: { p: "by Pix", pc: "by Pix or card", x: "by Pix or PayPal", xc: "by Pix, international credit card or PayPal" },
  es: { p: "por Pix", pc: "por Pix o tarjeta", x: "por Pix o PayPal", xc: "por Pix, tarjeta de crédito internacional o PayPal" },
};
// dias até o passeio contados pelo dia de São Paulo (igual ao cartaoOk da função asaas e ao painel)
const diasAte = (d: string) => (Date.parse(`${d}T00:00:00Z`) - Date.parse(new Date(Date.now() - 3 * 36e5).toISOString().slice(0, 10) + "T00:00:00Z")) / 864e5;
// cartão (Rodrigo 2026-12-26): 4 dias úteis de banco entre hoje e o passeio, sem contar os dois (igual ao cartaoOk da função asaas)
function feriadosBancarios(ano: number) {
  const a = ano % 19, b = Math.floor(ano / 100), c = ano % 100, d = Math.floor(b / 4), e = b % 4, f = Math.floor((b + 8) / 25), g = Math.floor((b - f + 1) / 3);
  const h = (19 * a + b - d - g + 15) % 30, i = Math.floor(c / 4), k = c % 4, l = (32 + 2 * e + 2 * i - h - k) % 7, m = Math.floor((a + 11 * h + 22 * l) / 451);
  const mes = Math.floor((h + l - 7 * m + 114) / 31), dia = ((h + l - 7 * m + 114) % 31) + 1;
  const p = Date.UTC(ano, mes - 1, dia), D = (n: number) => new Date(p + n * 864e5).toISOString().slice(0, 10);
  return new Set([`${ano}-01-01`, `${ano}-04-21`, `${ano}-05-01`, `${ano}-09-07`, `${ano}-10-12`, `${ano}-11-02`, `${ano}-11-15`, `${ano}-11-20`, `${ano}-12-24`, `${ano}-12-25`, `${ano}-12-31`, D(-48), D(-47), D(-2), D(60)]);
}
const uteisAte = (d: string) => {
  let t = Date.parse(new Date(Date.now() - 3 * 36e5).toISOString().slice(0, 10) + "T12:00:00Z"), n = 0;
  for (let i = 0; i < 60; i++) { t += 864e5; const s = new Date(t).toISOString().slice(0, 10); if (s >= d) break; const w = new Date(t).getUTCDay(); if (w !== 0 && w !== 6 && !feriadosBancarios(+s.slice(0, 4)).has(s)) n++; }
  return n;
};
// grupo (Rodrigo 2026-12-14, caso pedido 288): o WhatsApp do link cita todas as lanchas do grupo, não só a principal
const listaLanchas = (ns: string[], l: string) => ns.length < 2 ? (ns[0] || "") : ns.slice(0, -1).join(", ") + (({ pt: " e ", en: " and ", es: " y " } as Record<string, string>)[l] || " e ") + ns[ns.length - 1];
// parâmetros do pagamento_sinal_v2: lancha, urgência, data, horário, sinal, forma de pagamento, link
async function paramsV2(p: { id: number; lancha?: string; data: string; horario?: string; hora_ini?: string | null; hora_fim?: string | null }, l: string, cc: string, lancha: string, valor: string, link: string, ehGrupo = false) {
  const { data: pd } = await db.from("pedidos").select("lancha, bloqueio_id, pp_excecao, pagar_ate").eq("id", p.id).maybeSingle();
  const slug = String(p.lancha || pd?.lancha || ""), dias = diasAte(p.data), mb = slug === "miss-bardot", fora = cc !== "55";
  // cartão para estrangeiro só na Miss Bardot (igual ao cartaoOk da função asaas); antes o texto prometia cartão que a página não mostra
  const c = mb || (!fora && uteisAte(p.data) >= 4), pp = mb || !!pd?.pp_excecao || dias >= 3, F = FORMA[l] || FORMA.pt;
  // grupo: só Pix (Rodrigo 2026-12-10/14; a página do grupo só aceita Pix)
  // estrangeiro: a mensagem cita só o Pix (Rodrigo 29/12/2026: "Pix é sempre prioridade"; PayPal demora a cair e fica só como
  // último recurso, dentro da página do link). Os textos x/xc ficam no FORMA para voltar, se um dia precisar.
  void pp;
  const forma = ehGrupo || fora ? F.p : (c ? F.pc : F.p);
  const U = URG[l] || URG.pt;
  let urg = U.pouco;
  if (pd?.bloqueio_id) {
    const { data: pc } = await db.from("prazo_curto").select("ate").eq("bloqueio_id", pd.bloqueio_id).maybeSingle();
    if (pc?.ate) {
      // o tempo só aparece se o que falta bate com a regra do relançamento (tolerância de 10 min); senão, "por pouco tempo"
      const dur = dias <= 0 ? 40 : dias === 1 ? 60 : 120, falta = (Date.parse(pd.pagar_ate || pc.ate) - Date.now()) / 6e4;
      // Rodrigo 2026-12-14: o cliente nunca sabe quanto tempo tem para pagar; o texto é sempre "por pouco tempo"
      void dur; void falta;
    }
  }
  return [lancha, urg, dataLonga(p.data, l), horaTxt(p, l), valor, forma, link];
}
// Um link de pagamento por pedido no WhatsApp (22/12/2026, pedido 381): duas chamadas "link" no mesmo milissegundo (aprovação no
// app do iPhone) viam o pedido sem central e as duas mandavam o WhatsApp, com links iguais e só o w diferente.
// Agora o pedido é marcado (wa_central_em) ANTES de enviar, numa atualização só: a segunda chamada não acha o pedido livre e não
// manda. Se o envio não sair, a marca volta a vazio (o pedido continua no cartão "WhatsApp pendente", como antes).
type PedWa = { id: number; cliente: string; data: string; horario?: string; hora_ini?: string | null; hora_fim?: string | null };
async function waPagamento(p: PedWa, k: string, lancha: string, valor: string) {
  const marca = new Date().toISOString();
  const { data: livre, error } = await db.from("pedidos").update({ wa_central_em: marca }).eq("id", p.id).is("wa_central_em", null).select("id");
  if (error) { console.error("wa pagamento: marca", p.id, error.message); return false; }
  if (!livre?.length) { console.log("wa pagamento: já enviado ou enviando", p.id); return false; }
  let ok = false;
  try { ok = await waPagamentoEnvio(p, k, lancha, valor); }
  finally { if (!ok) await db.from("pedidos").update({ wa_central_em: null }).eq("id", p.id).eq("wa_central_em", marca); }
  return ok;
}
async function waPagamentoEnvio(p: PedWa, k: string, lancha: string, valor: string) {
  const KEY360 = await d360Key().catch(() => "");
  if (!WA_ON || (!KEY360 && (!WA_TOKEN || !WA_PHONE))) return false;
  const { data: cl } = await db.from("clientes").select("nome, whatsapp").eq("user_id", p.cliente).maybeSingle();
  // número da conversa primeiro (Rodrigo 2026-12-20, pedido 361): o Lucas lançou pelo número em que o cliente conversava, o e-mail
  // ligou o passeio a uma conta antiga com outro WhatsApp e o link caiu no "outro número". Igual aos avisos do notificar.
  // Mesma linha com/sem o 9 (mesmos 8 últimos dígitos) continua no da conta, que já recebia: o 9 em BR é decidido pela VPS (waDestino).
  const tPas = await telPasseio(p.id), tCta = String(cl?.whatsapp || "");
  const wTel = tPas && dig(tPas).slice(-8) !== dig(tCta).slice(-8) ? tPas : (tCta || tPas);
  const to = dig(wTel);
  if (to.length < 10 || to.length > 15) return false;
  const lg = String((await db.auth.admin.getUserById(p.cliente)).data?.user?.user_metadata?.lang || "");
  const cc = ddiDe(wTel);
  const l = WA_LANG[lg] ? lg : (cc === "55" || PT_DDI.includes(cc)) ? "pt" : ES_DDI.includes(cc) ? "es" : "en";
  const { data: pv, error: pe } = await db.from("wa_provas").insert({ tel_dig: to, origem: "pagamento" }).select("token").single();
  if (pe || !pv) { console.error("prova", pe?.message); return false; }
  const link = `${SITE}/pagar/?p=${p.id}&k=${k}&w=${pv.token}&l=${l}`;
  // grupo: todas as lanchas no {{lancha}} (principal primeiro) e forma "por Pix"; erro ao ler o grupo = segue como antes (só a principal)
  let ehGrupo = false;
  try {
    const g = await grupo(p.id);
    if (g.length > 1) {
      const ns: string[] = [];
      for (const m of g) ns.push((await db.from("lanchas").select("nome").eq("slug", m.lancha).maybeSingle()).data?.nome || m.lancha);
      lancha = listaLanchas(ns, l) + (({ pt: ` (combo de ${ns.length} lanchas)`, en: ` (${ns.length}-boat combo)`, es: ` (combo de ${ns.length} lanchas)` } as Record<string, string>)[l] || "");
      ehGrupo = true;
    }
  } catch (e) { console.error("wa grupo", e); }
  // quem recebe já tem conta (todo pedido tem cliente): primeiro o pagamento_sinal, que não manda "criar conta";
  // enquanto a Meta não aprovar, a 360dialog recusa e cai no modelo antigo (Rodrigo 2026-11-19, pedido 78)
  const env360 = (nome: string) => fetch("https://waba-v2.360dialog.io/messages", {
      method: "POST", headers: { "D360-API-KEY": KEY360, "content-type": "application/json" },
      body: JSON.stringify({ messaging_product: "whatsapp", recipient_type: "individual", to, type: "template",
        template: { name: nome, language: { code: WA_LANG[l] }, components: [
          { type: "body", parameters: [nomeOk(cl?.nome), lancha, dataLonga(p.data, l), horaTxt(p, l), valor, link].map(text => ({ type: "text", text })) },
        ] } }),
    });
  let r360: Response | null | undefined = null;
  // 2026-11-26 (Rodrigo): modelo novo "reservada para você por pouco tempo" com a forma de pagamento certa; no relançamento com
  // prazo curto diz o tempo (40 minutos / 1 hora / 2 horas). Enquanto a Meta não aprovar, a 360dialog recusa e segue o caminho antigo.
  const MODELOS_V2 = D360_MODELO_V2 ? [D360_MODELO_V2, ...D360_MODELO_V2_RESERVAS.filter(n => n !== D360_MODELO_V2)] : [];
  // grupo nunca é aprovado pelo dono (só o administrador, Rodrigo 2026-12-14)
  if (MODELOS_V2.length && D360_MODELO_DONO && !ehGrupo && await donoAprovou(p.id, [tPas, tCta, wTel]).catch(() => false)) MODELOS_V2.unshift(D360_MODELO_DONO);
  if (KEY360 && MODELOS_V2.length) {
    const v2 = await paramsV2(p, l, cc, lancha, valor, link, ehGrupo).catch(e => (console.error("v2", e), null));
    if (v2) for (const nome of MODELOS_V2) {
      r360 = await fetch("https://waba-v2.360dialog.io/messages", {
        method: "POST", headers: { "D360-API-KEY": KEY360, "content-type": "application/json" },
        body: JSON.stringify({ messaging_product: "whatsapp", recipient_type: "individual", to, type: "template",
          template: { name: nome, language: { code: WA_LANG[l] }, components: [
            { type: "body", parameters: v2.map(text => ({ type: "text", text })) },
          ] } }),
      }).catch(e => { console.error("wa pagamento:", nome, "sem resposta", e); return undefined; });
      // sem resposta (rede): a mensagem pode ter saído, então não manda outro modelo (evita mensagem dupla); fica no cartão "WhatsApp pendente"
      if (r360 === undefined) return false;
      if (r360.ok) break;
      // 5xx: a 360dialog pode ter entregue; não tenta outro modelo para não mandar duas vezes
      if (r360.status >= 500) { console.error("wa pagamento: modelo", nome, "erro", r360.status, (await r360.text()).slice(0, 200)); return false; }
      console.log("wa pagamento: modelo", nome, "recusado", r360.status, (await r360.text()).slice(0, 200)); r360 = null;
    }
  }
  if (!r360 && KEY360 && D360_MODELO_CONTA && D360_MODELO_CONTA !== D360_MODELO) {
    r360 = await env360(D360_MODELO_CONTA).catch(() => null);
    if (r360 && !r360.ok) { console.log("wa pagamento: modelo", D360_MODELO_CONTA, "recusado", r360.status, (await r360.text()).slice(0, 200)); r360 = null; }
  }
  const r = KEY360
    ? (r360 || await env360(D360_MODELO))
    : await fetch(`https://graph.facebook.com/v21.0/${WA_PHONE}/messages`, {
      method: "POST", headers: { authorization: `Bearer ${WA_TOKEN}`, "content-type": "application/json" },
      body: JSON.stringify({ messaging_product: "whatsapp", to, type: "template",
        template: { name: WA_MODELO, language: { code: WA_LANG[l] }, components: [
          { type: "body", parameters: [nomeOk(cl?.nome), lancha, dataLonga(p.data, l), valor].map(text => ({ type: "text", text })) },
          { type: "button", sub_type: "url", index: "0", parameters: [{ type: "text", text: `?p=${p.id}&k=${k}&w=${pv.token}&l=${l}` }] },
        ] } }),
    });
  if (!r.ok) { console.error("wa pagamento falhou", p.id, KEY360 ? "360dialog" : "graph", r.status, (await r.text()).slice(0, 400)); return false; }
  // o pedido já saiu do cartão "WhatsApp pendente": a marca foi posta antes do envio (waPagamento)
  console.log("wa pagamento ok", p.id, KEY360 ? "360dialog" : "graph");
  return true;
}

const brlv = (v: number) => "R$ " + v.toLocaleString("pt-BR", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
async function pushAdmins(msg: { title: string; body: string }, tag: string) {
  const { data: k } = await db.from("push_config").select("publica, privada").eq("id", 1).maybeSingle();
  if (!k) return;
  webpush.setVapidDetails("mailto:korvolive@gmail.com", k.publica, k.privada);
  const { data: adm } = await db.from("admins").select("user_id");
  const { data: subs } = await db.from("push_subs").select("endpoint, p256dh, auth").in("user_id", (adm || []).map((a: any) => a.user_id));
  for (const s of subs || []) {
    try { await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, JSON.stringify({ ...msg, url: "/login/", tag }), { TTL: 86400, urgency: "high" }); }
    catch (e: any) { if (e?.statusCode === 404 || e?.statusCode === 410) await db.from("push_subs").delete().eq("endpoint", s.endpoint); }
  }
}
// quem trouxe a reserva (Rodrigo 2026-11-13): mesmo texto do notificar; rpc origem_reserva, sem ela o aviso sai igual
const QUEM_ROT: Record<string, string> = { pt: "Quem trouxe", en: "Brought by", es: "Quién lo trajo" };
const QUEM_T: Record<string, Record<string, (n: string) => string>> = {
  pt: { vendedor: n => n ? `vendedor ${n}` : "vendedor", parceiro: n => n ? `parceiro ${n}` : "parceiro", lucas: () => "Lucas, pelo WhatsApp", dono: n => n ? `dono da lancha ${n}` : "dono da lancha", painel: () => "painel da Búzios Lanchas", site: () => "site, cliente direto" },
  en: { vendedor: n => n ? `seller ${n}` : "seller", parceiro: n => n ? `partner ${n}` : "partner", lucas: () => "Lucas, via WhatsApp", dono: n => n ? `boat owner ${n}` : "boat owner", painel: () => "Búzios Lanchas panel", site: () => "website, direct client" },
  es: { vendedor: n => n ? `vendedor ${n}` : "vendedor", parceiro: n => n ? `socio ${n}` : "socio", lucas: () => "Lucas, por WhatsApp", dono: n => n ? `dueño de la lancha ${n}` : "dueño de la lancha", painel: () => "panel de Búzios Lanchas", site: () => "sitio, cliente directo" },
};
const quemTxt = (o: any, l: string) => o?.tipo && QUEM_T[l]?.[o.tipo] ? QUEM_T[l][o.tipo](String(o.nome || "").trim()) : "";
async function origem(q: Record<string, number>) {
  try { const { data, error } = await db.rpc("origem_reserva", q); if (error) { console.error("origem", error.message); return null; } return data; }
  catch (e) { console.error("origem", e); return null; }
}
const comQuem = (m: { title: string; body: string }, o: any, l: string) => { const t = quemTxt(o, l); return t ? { ...m, body: `${m.body} ${QUEM_ROT[l]}: ${t}.` } : m; };
async function avisarAdmins(nome: string, valor: string, lancha: string, dia: string, pid: number, ok: boolean) {
  const o = await origem({ p_pedido: pid });
  const r = await restoPedido(pid);
  const { data: k } = await db.from("push_config").select("publica, privada").eq("id", 1).maybeSingle();
  if (!k) return 0;
  webpush.setVapidDetails("mailto:korvolive@gmail.com", k.publica, k.privada);
  const { data: adm } = await db.from("admins").select("user_id");
  const { data: subs } = await db.from("push_subs").select("endpoint, p256dh, auth, lang").in("user_id", (adm || []).map((a: any) => a.user_id));
  let n = 0;
  for (const s of subs || []) {
    const l = ["pt", "en", "es"].includes(s.lang) ? s.lang : "pt";
    try { await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, JSON.stringify({ ...comQuem(PUSH[l](nome || "—", valor, lancha, dataBR(dia), ok, TIPO[l](r)), o, l), url: "/login/", tag: `pp-${pid}` }), { TTL: 86400, urgency: "high" }); n++; }
    catch (e: any) { console.error("push falhou", e?.statusCode); if (e?.statusCode === 404 || e?.statusCode === 410) await db.from("push_subs").delete().eq("endpoint", s.endpoint); }
  }
  return n;
}

// Prazo vencido com preço novo do dono (Rodrigo 2026-11-15): enquanto o cliente não concordar com o valor exato, devolve "preco_novo" (409).
// Concordou: atualiza o pedido pelo alterar_pedido (sinal e PayPal acompanham), cancela cobrança aberta no Asaas e devolve null.
async function aceitarPreco(p: any, k: string, aceito: unknown): Promise<Response | null> {
  const { data: pn, error: epn } = await db.rpc("preco_novo_pedido", { pid: p.id });
  if (epn) { console.error("preco_novo_pedido", p.id, epn.message); return null; }
  if (!pn?.mudou) return null;
  if (Math.round(+(aceito as number) || 0) !== Math.round(+pn.valor)) return json({ erro: "preco_novo", antigo: pn.antigo, valor: pn.valor }, 409);
  const { data: al, error: ea } = await db.rpc("alterar_pedido", { pid: p.id, p_horario: p.horario, p_hi: p.hora_ini || null, p_hf: p.hora_fim || null, p_valor: pn.valor });
  if (ea || !al?.ok) {
    console.error("preco_novo alterar", p.id, ea?.message || al?.erro);
    const e = String(al?.erro || "");
    return json({ erro: ["ocupada", "pagando", "jetski"].includes(e) ? e : "preco_novo_falhou" }, 409);
  }
  const srk = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  await fetch(Deno.env.get("SUPABASE_URL") + "/functions/v1/asaas", { method: "POST", headers: { authorization: "Bearer " + srk, apikey: srk, "content-type": "application/json" }, body: JSON.stringify({ acao: "cancelar", pid: p.id }) })
    .then(async q => { if (!q.ok) console.error("asaas cancelar", q.status, (await q.text()).slice(0, 300)); }).catch(e => console.error("asaas cancelar", e));
  if (al.moeda && al.valor) await db.from("pedidos").update({ paypal_valor: fmt(al.moeda, +al.valor) }).eq("id", p.id);
  await pushAdmins({ title: "Cliente aceitou o valor novo 🔁", body: `Pedido ${p.id} (${dataBR(p.data)}): prazo vencido e o dono tinha mudado o preço. Novo total ${brlv(+al.preco)}, sinal ${brlv(+al.sinal)}.` }, `preco-${p.id}`).catch(e => console.error(e));
  return null;
}

Deno.serve(async req => {
  if (req.method === "OPTIONS") return new Response(null, { headers: CORS });
  try {
    if (req.method === "GET") {
      const u = new URL(req.url);
      const x = await carregar(Number(u.searchParams.get("p")), u.searchParams.get("k") || "");
      if (!x) return json({ erro: "link" }, 404);
      const { c, p, lancha, nome, g } = x;
      await moedaDoCliente(c, p, g).catch(e => console.error("moedaDoCliente", e));
      await ajustarGrupo(c, p, g).catch(e => console.error("ajustarGrupo", e));
      const sup = (await db.from("conversas").select("id").eq("tipo", "suporte").eq("cliente", p.cliente).maybeSingle()).data?.id || null;
      const vc = p.vendedor ? (await db.from("conversas").select("id").eq("tipo", "vendedor").eq("cliente", p.cliente).eq("vendedor", p.vendedor).maybeSingle()).data?.id || null : null;
      let vn = "";
      if (p.vendedor) for (const t of ["perfis", "clientes", "freelancers", "marinheiros"]) { // o vendedor pode ser dono, cliente ou marinheiro
        const n = (await db.from(t).select("nome").eq("user_id", p.vendedor).limit(1).maybeSingle()).data?.nome;
        if (n) { vn = String(n).trim().split(/\s+/)[0]; break; }
      }
      const pp = c.moeda !== "BRL" && ppPrazo(p) && !g.length; /* com vendedor também (29/12/2026): a comissão sai à parte, do preco_cliente - preco_base */ // grupo: só Pix e cartão (Asaas), que separam a parte de cada dono
      const vg = p.status === "pendente" && !c.pago_em && !p.comprovante_em ? await vaga(p.id) : "livre";
      // restante que o cliente paga no embarque (Rodrigo 2026-10-25): confirmado = o que está no passeio; antes = valor do pedido − cupom − sinal (igual ao confirmar_pago)
      let resto: number | null = null;
      if (p.status === "aprovado" && p.bloqueio_id) {
        const { data: a } = await db.from("anotacoes").select("valor, sinal").eq("bloqueio_id", p.bloqueio_id).maybeSingle();
        if (+a?.valor > 0) resto = Math.max(0, +a.valor - (+a.sinal || 0));
      }
      // pedido recusado ou cancelado: não há restante; passeio sem valor anotado: usa o valor do pedido
      if (resto === null && (p.status === "pendente" || p.status === "aprovado")) {
        const tot = (+p.preco_cliente || +p.preco_base || 0) - (+p.cupom_valor || 0);
        if (tot > 0 && +p.sinal_valor > 0 && tot >= +p.sinal_valor) resto = tot - +p.sinal_valor;
      }
      // grupo (Rodrigo 2026-11-19): a página explica quanto vai para cada lancha e cada jetski, tudo num pagamento só
      let itens: any[] | null = null;
      if (g.length) {
        itens = [];
        for (const m of g) {
          let rm: number | null = null;
          if (m.status === "aprovado" && m.bloqueio_id) {
            const { data: a } = await db.from("anotacoes").select("valor, sinal").eq("bloqueio_id", m.bloqueio_id).maybeSingle();
            if (+a?.valor > 0) rm = Math.max(0, +a.valor - (+a.sinal || 0));
          }
          if (rm === null) {
            const tot = (+m.preco_cliente || +m.preco_base || 0) - (m.id === p.id ? +p.cupom_valor || 0 : 0);
            if (tot > 0 && +m.sinal_valor > 0 && tot >= +m.sinal_valor) rm = tot - +m.sinal_valor;
          }
          itens.push({ lancha: (await db.from("lanchas").select("nome").eq("slug", m.lancha).maybeSingle()).data?.nome || m.lancha, pessoas: m.pessoas,
            sinal: +m.sinal_valor || 0, resto: rm,
            jetski: (+m.jetski_valor > 0 || +m.jetski_cortesia > 0) && m.jetski_ini ? { min: +m.jetski_min || 0, cort: +m.jetski_cortesia || 0, ini: String(m.jetski_ini || "").slice(0, 5), valor: +m.jetski_valor || 0, solo: !!m.jetski_solo } : null });
        }
        resto = itens.every((i: any) => typeof i.resto === "number") ? itens.reduce((a: number, i: any) => a + i.resto, 0) : null;
      }
      // recibo (Rodrigo 2026-10-29): só depois do pagamento conferido (PayPal/Asaas automático) ou da reserva confirmada pelo administrador (Pix com comprovante)
      let recibo: Record<string, unknown> | null = null;
      if ((p.status === "aprovado" && p.bloqueio_id) || (c.pago_em && p.status === "pendente")) { // recusado ou cancelado: sem recibo
        const { data: pa } = await db.from("pagamentos_asaas").select("metodo, valor, pago_em, asaas_id").eq("pedido", p.id).not("pago_em", "is", null).order("pago_em", { ascending: false }).limit(1).maybeSingle();
        if (pa && g.length) { // grupo: a linha da principal ficou só com a parte dela; o recibo mostra a cobrança inteira
          const { data: irm } = await db.from("pagamentos_asaas").select("valor").eq("asaas_real", pa.asaas_id);
          pa.valor = Math.round(((+pa.valor || 0) + (irm || []).reduce((a: number, x: any) => a + (+x.valor || 0), 0)) * 100) / 100;
        }
        const a = p.bloqueio_id ? (await db.from("anotacoes").select("sinal").eq("bloqueio_id", p.bloqueio_id).maybeSingle()).data : null;
        const forma = pa ? (pa.metodo === "cartao" ? "cartao" : "pix") : c.pago_em && c.moeda !== "BRL" ? "paypal" : "pix";
        recibo = { nome: String((await db.from("clientes").select("nome").eq("user_id", p.cliente).maybeSingle()).data?.nome || "").trim().slice(0, 80), forma,
          em: pa?.pago_em || c.pago_em || p.comprovante_em || null, valor_brl: pa ? +pa.valor : ((+a?.sinal || +p.sinal_valor) ? (+a?.sinal || +p.sinal_valor) + (+p.jetski_valor || 0) + (+p.fotografo_valor || 0) + (+p.pesca_valor || 0) + (+p.barman_valor || 0) + (+p.mercado_valor || 0) : (c.moeda === "BRL" ? +c.valor : 0)) || null,
          valor_txt: forma === "paypal" ? c.pago_valor || fmt(c.moeda, +c.valor) : null };
        // recibo e termo de aceite (Rodrigo 2026-11-22): o registro do aceite vai junto no mesmo recibo
        const { data: ta } = await db.from("aceites_termo").select("versao, aceito_em, ip, nome, cpf").eq("pedido", p.id).order("aceito_em", { ascending: false }).limit(1).maybeSingle();
        if (ta) {
          const cpf = ta.cpf || (await db.from("asaas_clientes").select("cpf").eq("user_id", p.cliente).maybeSingle()).data?.cpf;
          recibo.termo = { versao: ta.versao, em: ta.aceito_em, ip: ta.ip || null, nome: ta.nome || recibo.nome || null, cpf: mascCpf(cpf) };
        }
      }
      // prazo vencido e o dono mudou o preço: a página mostra o valor novo e pede o "concordo" antes de pagar (Rodrigo 2026-11-15)
      let preco_novo: unknown = null;
      if (p.status === "pendente" && p.prazo_vencido_em && !c.pago_em && !c.captura && !p.comprovante_em) {
        const { data: pn, error: epn } = await db.rpc("preco_novo_pedido", { pid: p.id });
        if (epn) console.error("preco_novo_pedido", p.id, epn.message);
        else if (pn?.mudou) preco_novo = { antigo: +pn.antigo, valor: +pn.valor };
      }
      const pix_topo = c.moeda !== "BRL" ? await pixTopo(p.cliente).catch(() => true) : true;
      // estrangeiro mesmo com a página em reais (Rodrigo 29/12/2026, caso Guadalupe: "quando for estrangeiro você resolve"): a página nunca pede CPF a ele no Pix
      const ecl = (await db.from("clientes").select("pais, whatsapp").eq("user_id", p.cliente).maybeSingle()).data;
      const ecc = ddiCliente(ecl?.pais, ecl?.whatsapp);
      const estrangeiro = !!ecc && ecc !== "55";
      // o cliente pode mudar data/horário sozinho antes de pagar (Rodrigo 2026-11-24); a regra completa é conferida no banco
      const muda = !g.length && p.status === "pendente" && !c.pago_em && !c.captura && !p.comprovante_em && !p.vendedor && !p.bloqueio_id
        && !(+p.jetski_valor > 0) && !p.fotografo && !p.barman && !p.mercado && ["manha", "tarde", "dia"].includes(String(p.horario)) && !p.hora_ini;
      // lancha parceira com data/horário mudado: o pagamento espera o dono aprovar de novo
      const espera_dono = p.status === "pendente" && !p.sinal_liberado_em && !c.pago_em && !p.comprovante_em;
      // conta criada pelo link sem senha (Rodrigo 2026-12-01): depois de pagar, a página oferece "Crie sua senha" para entrar no app
      // segurança 23/12: passadas 24 h do pagamento a página deixa de oferecer (a senha é criada no app, com código no WhatsApp)
      const sem_senha = (await semSenha(p.cliente)) && (await senhaJanela(p, c)) !== "passou";
      // forma do restante no embarque (Rodrigo 2026-12-07): grupo só diz cartão se todas as lanchas aceitam
      const slugs: string[] = g.length ? g.map((m: any) => m.lancha) : [p.lancha];
      const { data: ce } = await db.from("lanchas").select("slug, cartao_embarque").in("slug", slugs);
      const cartao_emb = slugs.every((x) => (ce || []).some((r: any) => r.slug === x && r.cartao_embarque));
      const foto = await fotoInfo(p, c, g, vg).catch(e => (console.error("fotoInfo", e), { fotografo: null, fotografos: null, foto_lotado: false }));
      const bar = await barmanInfo(p, c, g).catch(e => (console.error("barmanInfo", e), { barman: null, barmans: null, barman_lotado: false }));
      const merc = await mercadoInfo(p, c, g).catch(e => (console.error("mercadoInfo", e), { mercado: null, mercados: null }));
      return json({ ...foto, ...bar, ...merc, estrangeiro, foto_fora: vg === "fotografo", barman_fora: vg === "barman", mercado_fora: vg === "mercado", sem_senha, cartao_emb, muda, espera_dono, pix_topo, preco_novo, recibo, cliente_id: pp ? Deno.env.get("PAYPAL_CLIENT_ID") || "" : "", pp_prazo: !ppPrazo(p) || !!g.length, ambiente: API.includes("sandbox") ? "sandbox" : "live",
        pedido: p.id, lancha, data: p.data, horario: p.horario, hora_ini: p.hora_ini, hora_fim: p.hora_fim, pessoas: g.length ? g.reduce((a: number, m: any) => a + (+m.pessoas || 0), 0) || p.pessoas : p.pessoas, nome, moeda: c.moeda, valor: +c.valor, texto: fmt(c.moeda, +c.valor),
        sinal_brl: g.length ? (g.reduce((a: number, m: any) => a + sinalDe(m), 0) || null) : +p.sinal_valor > 0 ? +p.sinal_valor + (+p.jetski_valor || 0) + (+p.fotografo_valor || 0) + (+p.pesca_valor || 0) + (+p.barman_valor || 0) + (+p.mercado_valor || 0) : null, resto_brl: resto, itens,
        // jetski (Rodrigo 2026-11-15): a central mostra a lancha e o jetski em linhas separadas; o sinal da lancha é só da lancha; cort = minutos de cortesia (opcional)
        lancha_sinal: g.length ? null : +p.sinal_valor || null, lancha_total: !g.length && resto !== null && +p.sinal_valor > 0 ? resto + +p.sinal_valor : null,
        jetski: !g.length && (+p.jetski_valor > 0 || +p.jetski_cortesia > 0) && p.jetski_ini ? { min: +p.jetski_min || 0, cort: +p.jetski_cortesia || 0, ini: String(p.jetski_ini || "").slice(0, 5), valor: +p.jetski_valor || 0, solo: !!p.jetski_solo, qtd: +p.jetski_qtd || 1 } : null,
        // kits de pesca (Rodrigo 2026-12-10): pagos inteiros junto com o sinal; o líquido do dono vai no repasse dele
        pesca: !g.length && +p.pesca_valor > 0 ? { kits: +p.pesca_kits || 0, valor: +p.pesca_valor } : null, pago_em: c.pago_em, pago_valor: c.pago_valor, comprovante_em: p.comprovante_em, status: p.status,
        confirmada: p.status === "aprovado" && !!p.bloqueio_id, indisponivel: vg === "ocupada" || (p.status === "recusado" && !c.pago_em), pagando: vg === "pagando", jetski_fora: vg === "jetski" /* prazo vencido e o jetski foi para outro (2026-11-15) */, chat: sup, chat_vendedor: vc, vendedor: p.vendedor ? vn || "—" : null, aceite: p.politica_versao === TERMO_VERSAO ? p.politica_aceita_em || null : null });
    }
    const b = await req.json().catch(() => ({}));

    if (b.acao === "link") {
      const auth = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, ""), srkL = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
      // robô da VPS (chave de serviço): cliente que já tem conta não recebe convite, então o painel manda o link sozinho
      // depois do /lancar do Lucas (Rodrigo 2026-11-19, pedido 78: o link só saiu quando ele acordou e tocou no app)
      // a VPS usa a sessão do painel, que é de operador: operador também pode (mesma regra do "trocar"/"alterar")
      const servicoL = !!srkL && auth === srkL;
      let admL = false;
      if (!servicoL) {
        const uid = (await db.auth.getUser(auth)).data?.user?.id;
        if (!uid) return json({ erro: "login" }, 401);
        admL = await ehAdmin(uid, auth);
        const oprL = !admL && !!(await db.from("papeis_painel").select("papel").eq("user_id", uid).eq("papel", "operador").maybeSingle()).data;
        if (!admL && !oprL) return json({ erro: "admin" }, 403);
      }
      const pid = Number(b.pid), moeda = String(b.moeda || "USD").toUpperCase();
      let valor = Math.round(Number(b.valor) * 100) / 100;
      if (!(valor > 0) || !SYM[moeda]) return json({ erro: "valor" }, 400);
      if (!admL && moeda !== "BRL") return json({ erro: "moeda" }, 400); // robô/operador: só em reais, com o valor do banco
      const { data: p } = await db.from("pedidos").select("id, cliente, lancha, data, horario, hora_ini, hora_fim, status, sinal_liberado_em, vendedor, sinal_valor, jetski_valor, fotografo_valor, pesca_valor, barman_valor, mercado_valor").eq("id", pid).maybeSingle();
      if (!p || p.status !== "pendente" || !p.sinal_liberado_em) return json({ erro: "pedido" }, 400);
      if (!admL && !(+p.sinal_valor > 0)) return json({ erro: "sinal" }, 400);
      // grupo (2026-11-19): só a principal tem link, com o total do grupo; as outras lanchas usam o mesmo link
      const gL = await grupo(pid);
      if (gL.length > 1) {
        if (!gL[0]?.principal || +gL[0].id !== pid) return json({ erro: "grupo" }, 409);
        if (moeda !== "BRL") return json({ erro: "moeda" }, 400); // a página converte sozinha para o estrangeiro
        valor = totalGrupo(gL);
        if (!(valor > 0)) return json({ erro: "sinal" }, 400);
      }
      // em reais o valor vem do banco, não da tela: sinal da lancha + jetski inteiro (revisão de segurança 2026-11-15)
      if (moeda === "BRL" && +p.sinal_valor > 0 && gL.length < 2) valor = Math.round((+p.sinal_valor + (+p.jetski_valor || 0) + (+p.fotografo_valor || 0) + (+p.pesca_valor || 0) + (+p.barman_valor || 0) + (+p.mercado_valor || 0)) * 100) / 100; // + fotógrafo (2026-12-09)
      // com vendedor: antes só Pix (Rodrigo, 2026-10-22); desde 29/12/2026 o estrangeiro de vendedor também paga em PayPal (caso Guadalupe, CPF do Pix)
      const { data: old } = await db.from("pagamentos_pp").select("token, pago_em, captura").eq("pedido", pid).maybeSingle();
      if (old?.pago_em || old?.captura) return json({ erro: "pago" }, 409); // pago ou em análise no PayPal: o valor não muda mais
      const { data: c, error } = await db.from("pagamentos_pp").upsert({ pedido: pid, moeda, valor, order_id: null, atualizado_em: new Date().toISOString(), ...(old ? { token: old.token } : {}) }, { onConflict: "pedido" }).select("token").single();
      if (error) throw error;
      const url = `${SITE}/pagar/?p=${pid}&k=${c.token}`, texto = fmt(moeda, valor);
      await db.from("pedidos").update({ paypal_link: url, paypal_valor: texto, atualizado_em: new Date().toISOString() }).eq("id", pid);
      const lancha = (await db.from("lanchas").select("nome").eq("slug", p.lancha).maybeSingle()).data?.nome || p.lancha;
      const enviado = b.email === false ? false : await email(p.cliente, url, lancha, p.data, texto, moeda === "BRL", await cartaoEmb(p.lancha).catch(() => false)).catch(e => (console.error(e), false));
      // WhatsApp automático: só na primeira vez que o link é criado (mudar o valor depois não manda de novo)
      const wa = b.email === false || old ? false : await waPagamento(p, c.token, lancha, texto).catch(e => (console.error("wa", e), false));
      return json({ link: url, texto, email: enviado, wa });
    }

    // a página aberta pelo botão do WhatsApp oficial: o link só chegou naquele número, então confirma o WhatsApp do cliente do pedido
    if (b.acao === "wa") {
      const x = await carregar(Number(b.p), String(b.k || ""));
      const w = String(b.w || "");
      if (!x || !/^[0-9a-f-]{36}$/i.test(w)) return json({ ok: false });
      // só confirma para o próprio cliente do pedido, logado neste aparelho (revisão de segurança 2026-10-30: quem
      // cadastrasse o número de outra pessoa faria o dono do número confirmar a conta errada só por abrir o link)
      const auth = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
      const uid = auth ? (await db.auth.getUser(auth)).data?.user?.id : null;
      if (!uid || uid !== x.p.cliente) return json({ ok: false });
      const { data: pv } = await db.from("wa_provas").select("tel_dig, usado_em, criado_em").eq("token", w).eq("origem", "pagamento").maybeSingle();
      if (!pv || pv.usado_em || Date.parse(pv.criado_em) < Date.now() - 30 * 864e5) return json({ ok: false });
      const { data: cl } = await db.from("clientes").select("whatsapp, whatsapp_ok_em").eq("user_id", x.p.cliente).maybeSingle();
      if (!cl || dig(cl.whatsapp).slice(-10) !== String(pv.tel_dig).slice(-10)) return json({ ok: false });
      await db.from("wa_provas").update({ usado_em: new Date().toISOString() }).eq("token", w).is("usado_em", null);
      if (!cl.whatsapp_ok_em) await db.from("clientes").update({ whatsapp_ok_em: new Date().toISOString() }).eq("user_id", x.p.cliente);
      return json({ ok: true });
    }

    // robô (dono-aprovacao, chave de serviço): pedido do site com sinal liberado sozinho (lancha com reserva automática) cuja
    // central já existe (o app do cliente cria) mas o link ainda não foi pelo WhatsApp: manda o mesmo WhatsApp do "Liberar pagamento"
    // (Rodrigo 2026-11-24: aprovação automática, do dono ou do administrador tem que dar o mesmo resultado para o cliente)
    if (b.acao === "avisar_wa") {
      const tok = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, ""), srk = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
      if (!srk || tok !== srk) return json({ erro: "chave" }, 403);
      const pid = Number(b.pid);
      const { data: p } = await db.from("pedidos").select("id, cliente, lancha, data, horario, hora_ini, hora_fim, status, sinal_liberado_em, wa_central_em, comprovante_em").eq("id", pid).maybeSingle();
      if (!p || p.status !== "pendente" || !p.sinal_liberado_em || p.wa_central_em || p.comprovante_em) return json({ erro: "pedido" }, 400);
      const { data: c } = await db.from("pagamentos_pp").select("token, moeda, valor, pago_em, captura").eq("pedido", pid).maybeSingle();
      if (!c || c.pago_em || c.captura) return json({ erro: "central" }, 400);
      const lancha = (await db.from("lanchas").select("nome").eq("slug", p.lancha).maybeSingle()).data?.nome || p.lancha;
      const wa = await waPagamento(p, c.token, lancha, fmt(c.moeda, +c.valor)).catch(e => (console.error("wa", e), false));
      return json({ wa });
    }

    // robô (asaas expirar, com a chave de serviço): PayPal em análise que já foi liberado ou recusado
    if (b.acao === "pendentes") {
      const tok = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, ""), srk = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
      if (!srk || tok !== srk) return json({ erro: "chave" }, 403);
      const { data: rs } = await db.from("pagamentos_pp").select("pedido, token, order_id, captura").not("captura", "is", null).is("pago_em", null).limit(20);
      let pagos = 0, recusados = 0;
      for (const r of rs || []) {
        try {
          const x = await carregar(+r.pedido, r.token);
          if (!x || !r.order_id) continue;
          const o = await pp(`/v2/checkout/orders/${r.order_id}`, undefined, "GET");
          const cap = o?.purchase_units?.[0]?.payments?.captures?.find((k: any) => k.id === r.captura);
          if (cap?.status === "COMPLETED") { await fechar({ ...o, purchase_units: [{ ...o.purchase_units[0], payments: { captures: [cap] } }] }, x.c, x.p, x.lancha, x.nome); pagos++; }
          else if (cap && ["DECLINED", "FAILED", "REFUNDED", "PARTIALLY_REFUNDED"].includes(cap.status)) {
            await db.from("pagamentos_pp").update({ captura: null, order_id: null, atualizado_em: new Date().toISOString() }).eq("pedido", r.pedido).is("pago_em", null); // a ordem recusada sai junto: com ela guardada o cliente não conseguia tentar de novo pelo PayPal (revisão 21/12)
            await pushAdmins({ title: "PayPal recusou o pagamento ❌", body: `O pagamento em análise do pedido ${r.pedido} (${x.lancha}, ${dataBR(x.p.data)}) não foi aprovado pelo PayPal (${cap.status}). A data está livre de novo.` }, `pprec-${r.pedido}`).catch(e => console.error(e));
            recusados++;
          }
        } catch (e) { console.error("pendente", r.pedido, e); }
      }
      return json({ pagos, recusados });
    }

    // troca 4h <-> 7h antes do pagamento (Rodrigo 2026-11-12: quem troca é o administrador, no app, ou o Lucas, pela ponte com a chave de serviço;
    // o cliente pede e a gente troca). A função do banco confere tudo (livre, preço de tabela, sem pagamento).
    if (b.acao === "trocar" || b.acao === "alterar") {
      const tok = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, ""), srk0 = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
      const servico = !!srk0 && tok === srk0;
      const uid = servico ? null : tok ? (await db.auth.getUser(tok)).data?.user?.id : null;
      const adm = await ehAdmin(uid, tok);
      // operador = a sessão do painel que a ponte do Lucas usa na VPS
      const opr = !adm && !!uid && !!(await db.from("papeis_painel").select("papel").eq("user_id", uid).eq("papel", "operador").maybeSingle()).data;
      if (!servico && !adm && !opr) return json({ erro: "admin" }, 403);
      const { data: pd } = await db.from("pedidos").select("id, cliente, lancha, data, horario, hora_ini, bloqueio_id").eq("id", Number(b.pid)).maybeSingle();
      if (!pd) return json({ erro: "pedido" }, 404);
      // grupo: as lanchas ficam sempre no mesmo horário; mudar uma só quebraria isso (muda antes de juntar)
      if ((await grupo(pd.id)).length > 1) return json({ erro: "grupo" }, 409);
      const x = { p: pd, lancha: (await db.from("lanchas").select("nome").eq("slug", pd.lancha).maybeSingle()).data?.nome || pd.lancha,
        nome: String((await db.from("clientes").select("nome").eq("user_id", pd.cliente).maybeSingle()).data?.nome || "").trim().split(/\s+/)[0] };
      if (await tardeCombinado(x.p)) return json({ erro: "passou" }, 409);
      // revisão 2026-11-13: no alterar, confere também o horário NOVO (40 min antes do início combinado)
      if (b.acao === "alterar" && await tardeCombinado({ ...x.p, horario: String(b.horario || x.p.horario), hora_ini: /^\d{2}:\d{2}$/.test(String(b.hora_ini || "")) ? String(b.hora_ini) : null })) return json({ erro: "passou" }, 409);
      // alterar (Lucas pela ponte ou administrador): horário livre, duração e valor; o valor vem de quem chama, já com as regras de cotação
      const hm = (v: unknown) => /^\d{2}:\d{2}$/.test(String(v || "")) ? String(v) : null;
      const { data: r, error: re } = b.acao === "alterar"
        ? await db.rpc("alterar_pedido", { pid: x.p.id, p_horario: String(b.horario || ""), p_hi: hm(b.hora_ini), p_hf: hm(b.hora_fim), p_valor: Number(b.valor), p_sinal: b.sinal == null || b.sinal === "" ? null : Number(b.sinal) })
        : await db.rpc("trocar_horario_pedido", { pid: x.p.id, novo: String(b.h || "") });
      if (re) { console.error("trocar", re.message); return json({ erro: "falhou" }, 500); }
      if (!r?.ok) return json({ erro: r?.erro || "falhou" }, 409);
      // cobrança aberta no Asaas com o sinal antigo: cancela já, para ninguém pagar o valor velho
      const srk = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
      await fetch(Deno.env.get("SUPABASE_URL") + "/functions/v1/asaas", { method: "POST", headers: { authorization: "Bearer " + srk, apikey: srk, "content-type": "application/json" }, body: JSON.stringify({ acao: "cancelar", pid: x.p.id }) })
        .then(async q => { if (!q.ok) console.error("asaas cancelar", q.status, (await q.text()).slice(0, 300)); }).catch(e => console.error("asaas cancelar", e));
      const txt = r.moeda && r.valor ? fmt(r.moeda, +r.valor) : null;
      if (txt) await db.from("pedidos").update({ paypal_valor: txt }).eq("id", x.p.id);
      const H: Record<string, string> = { manha: "manhã (4h)", tarde: "tarde (4h)", dia: "dia todo (7h)" };
      const para = r.hi ? `${String(r.hi).replace(":00", "h")} às ${String(r.hf).replace(":00", "h")}` : H[r.para] || r.para;
      if (servico || opr) await pushAdmins({ title: "Pedido alterado 🔁", body: `Pedido ${x.p.id} de ${x.nome || "cliente"} (${x.lancha}, ${dataBR(x.p.data)}): agora ${para}. Novo total ${brlv(+r.preco)}${r.sinal ? `, sinal ${brlv(+r.sinal)}` : ""}.` }, `troca-${x.p.id}`).catch(e => console.error(e));
      return json({ ok: true, ...r });
    }

    // o próprio cliente muda data (até 7 dias da data pedida) e horário na página de pagamento, antes de pagar (Rodrigo 2026-11-24).
    // O link (p + k) é a credencial, como no resto da página. O banco confere tudo: livre, preço de tabela do novo dia, sem pagamento,
    // e na lancha parceira tira a liberação do sinal até o dono aprovar de novo (a função dono-aprovacao manda o pedido sozinha).
    if (b.acao === "opcoes_cliente" || b.acao === "alterar_cliente") {
      const xa = await carregar(Number(b.p), String(b.k || ""));
      if (!xa) return json({ erro: "link" }, 404);
      if (xa.g.length) return json({ erro: "lucas" }, 409);
      if (xa.c.pago_em || xa.c.captura) return json({ erro: "pago" }, 409);
      if (b.acao === "opcoes_cliente") {
        const { data: r, error } = await db.rpc("cliente_opcoes_pedido", { pid: xa.p.id });
        if (error) { console.error("opcoes cliente", error.message); return json({ erro: "falhou" }, 500); }
        if (!r?.ok) return json({ erro: r?.erro || "falhou" });
        // tira o que já passou do horário de venda (mesma regra do pagamento: até 40 min antes do início)
        const dias = [];
        for (const d of r.dias || []) {
          const ops = [];
          for (const o of d.opcoes || []) if (o.atual || !(await tardeCombinado({ data: d.data, horario: o.horario, hora_ini: null, bloqueio_id: null }))) ops.push(o);
          if (ops.length) dias.push({ ...d, opcoes: ops });
        }
        return json({ ok: true, atual_data: r.atual_data, atual_horario: r.atual_horario, dias });
      }
      const dt = String(b.data || ""), h = String(b.horario || "");
      if (!/^\d{4}-\d{2}-\d{2}$/.test(dt) || !["manha", "tarde", "dia"].includes(h)) return json({ erro: "horario" }, 400);
      if (await tardeCombinado({ data: dt, horario: h, hora_ini: null, bloqueio_id: null })) return json({ erro: "passou" }, 409);
      const { data: r, error } = await db.rpc("cliente_alterar_pedido", { pid: xa.p.id, d: dt, h });
      if (error) { console.error("alterar cliente", error.message); return json({ erro: "falhou" }, 500); }
      if (!r?.ok) return json({ erro: r?.erro || "falhou" }, 409);
      // cobrança aberta no Asaas com o valor antigo: cancela já, para ninguém pagar o valor velho
      const srk = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
      await fetch(Deno.env.get("SUPABASE_URL") + "/functions/v1/asaas", { method: "POST", headers: { authorization: "Bearer " + srk, apikey: srk, "content-type": "application/json" }, body: JSON.stringify({ acao: "cancelar", pid: xa.p.id }) })
        .then(async q => { if (!q.ok) console.error("asaas cancelar", q.status, (await q.text()).slice(0, 300)); }).catch(e => console.error("asaas cancelar", e));
      if (r.moeda && r.valor) await db.from("pedidos").update({ paypal_valor: fmt(r.moeda, +r.valor) }).eq("id", xa.p.id);
      const H: Record<string, string> = { manha: "manhã (10h às 14h)", tarde: "tarde (14h às 18h)", dia: "dia todo (10h às 17h)" };
      await pushAdmins({ title: "Cliente mudou o pedido 🔁", body: `Pedido ${xa.p.id} de ${xa.nome || "cliente"} (${xa.lancha}): agora ${dataBR(r.data)}, ${H[h] || h}. Novo total ${brlv(+r.preco)}, sinal ${brlv(+r.sinal)}.` +
        (r.espera_dono ? (r.parceira ? " O dono recebe o pedido de aprovação de novo." : " Data especial: libere o pagamento no app.") : "") }, `troca-${xa.p.id}`).catch(e => console.error(e));
      return json({ ok: true, espera_dono: !!r.espera_dono });
    }

    // fotógrafo (Rodrigo 2026-12-09): o cliente põe, troca ou tira o fotógrafo na central antes de pagar (f = id ou null)
    if (b.acao === "fotografo") {
      const xf = await carregar(Number(b.p), String(b.k || ""));
      if (!xf) return json({ erro: "link" }, 404);
      if (xf.c.pago_em || xf.c.captura || !(await soltarOrdem(xf.c))) return json({ erro: "pago" }, 409);
      if (xf.p.status !== "pendente" || xf.p.comprovante_em) return json({ erro: "status" }, 409);
      return await fotoDefinir(xf.c, xf.p, xf.g, b.f ? String(b.f) : null, typeof b.uso === "boolean" ? b.uso : null);
    }
    // barman (2026-12-16): põe, troca os itens ou tira antes de pagar (b = id da empresa ou null; itens = [{id, qtd}])
    if (b.acao === "barman") {
      const xb = await carregar(Number(b.p), String(b.k || ""));
      if (!xb) return json({ erro: "link" }, 404);
      if (xb.c.pago_em || xb.c.captura || !(await soltarOrdem(xb.c))) return json({ erro: "pago" }, 409);
      if (xb.p.status !== "pendente" || xb.p.comprovante_em) return json({ erro: "status" }, 409);
      return await barmanDefinir(xb.c, xb.p, xb.g, b.b ? String(b.b) : null, b.itens);
    }

    // bebidas do mercado (2026-12-18): põe, troca os itens ou tira antes de pagar (m = id do mercado ou null; itens = [{id, qtd}])
    if (b.acao === "mercado") {
      const xm = await carregar(Number(b.p), String(b.k || ""));
      if (!xm) return json({ erro: "link" }, 404);
      if (xm.c.pago_em || xm.c.captura || !(await soltarOrdem(xm.c))) return json({ erro: "pago" }, 409);
      if (xm.p.status !== "pendente" || xm.p.comprovante_em) return json({ erro: "status" }, 409);
      return await mercadoDefinir(xm.c, xm.p, xm.g, b.m ? String(b.m) : null, b.itens);
    }

    // o cliente concordou com o valor novo na página (prazo vencido e o dono mudou o preço)
    if (b.acao === "aceitar_preco") {
      const xa = await carregar(Number(b.p), String(b.k || ""));
      if (!xa) return json({ erro: "link" }, 404);
      if (xa.c.pago_em || xa.c.captura) return json({ erro: "pendente" }, 409);
      if (xa.p.status !== "pendente" || !xa.p.prazo_vencido_em) return json({ ok: true });
      if (await tardeCombinado(xa.p)) return json({ erro: "passou" }, 409);
      const r = await aceitarPreco(xa.p, String(b.k), b.aceito);
      return r || json({ ok: true });
    }

    // criar a senha da conta que nasceu sem senha pelo link da pré-reserva (Rodrigo 2026-12-01: "deixa pagar primeiro", senha simples).
    // O link (p + k) só chegou no WhatsApp do cliente. Só vale enquanto a conta não tem senha escolhida; nunca troca uma senha que a pessoa já criou.
    if (b.acao === "senha") {
      const xs = await carregar(Number(b.p), String(b.k || ""));
      if (!xs) return json({ erro: "link" }, 404);
      const senha = String(b.senha || "");
      if (senha.length < 6 || senha.length > 72) return json({ erro: "curta" }, 400);
      if (!(await semSenha(xs.p.cliente))) return json({ erro: "ja_tem" }, 409);
      // revisão 02/12: só depois de pago (é quando a página oferece a senha), para um link encaminhado antes do pagamento não virar a conta de outra pessoa
      // revisão 21/12: o sinal_valor > 0 saiu da conta (é o sinal a cobrar, existe em todo pedido liberado, pago ou não, e deixava a trava sempre aberta)
      // segurança 23/12: só nas 24 h depois do pagamento. O link não expira e pode ter sido encaminhado (amigo que pagou, grupo);
      // depois disso a senha é criada no app, com o código que chega no WhatsApp do próprio cliente
      const jan = await senhaJanela(xs.p, xs.c);
      if (jan === "nao_pago") return json({ erro: "falhou" }, 409);
      if (jan === "passou") return json({ erro: "expirou" }, 409);
      const { error } = await db.auth.admin.updateUserById(xs.p.cliente, { password: senha, user_metadata: { sem_senha: null } });
      if (error) { console.error("senha pedido", xs.p.id, error.message); return json({ erro: /weak|pwned|easy to guess/i.test(error.message) ? "fraca" : "falhou" }, 400); }
      const tel = String((await db.from("clientes").select("whatsapp").eq("user_id", xs.p.cliente).maybeSingle()).data?.whatsapp || "");
      return json({ ok: true, tel: tel.length >= 4 ? "•••• " + tel.slice(-4) : "" }); // só o final: o cliente sabe o próprio número
    }

    // aceite dos termos do passeio (Rodrigo 2026-11-15, termos completos 2026-11-22): a página grava quando o cliente marca
    // "Li e aceito"; uma vez por versão, só pedido pendente. O registro completo vai para aceites_termo.
    if (b.acao === "aceite") {
      const xa = await carregar(Number(b.p), String(b.k || ""));
      if (!xa) return json({ erro: "link" }, 404);
      if (xa.p.politica_aceita_em && xa.p.politica_versao === TERMO_VERSAO) return json({ ok: true, em: xa.p.politica_aceita_em });
      if (xa.p.status !== "pendente") return json({ erro: "status" }, 409);
      const em = new Date().toISOString();
      const { data: up } = await db.from("pedidos").update({ politica_aceita_em: em, politica_versao: TERMO_VERSAO }).eq("id", xa.p.id)
        .or(`politica_versao.is.null,politica_versao.neq.${TERMO_VERSAO}`).select("id");
      if (up?.length) await gravarAceite(req, xa.p, b.l);
      return json({ ok: true, em });
    }

    const x = await carregar(Number(b.p), b.k);
    if (!x) return json({ erro: "link" }, 404);
    let { c, p } = x;
    const { lancha, nome } = x;
    if (c.pago_em) return json({ pago: true });
    if (p.status !== "pendente") return json({ erro: p.status === "recusado" ? "ocupada" : "status" }, 409);

    if (c.moeda === "BRL") return json({ erro: "pix" }, 400); // PayPal só para estrangeiro (com ou sem vendedor desde 29/12/2026)
    if ((b.acao === "criar" || b.acao === "capturar") && x.g.length) return json({ erro: "pix" }, 400); // grupo: só Asaas (separa a parte de cada dono)
    if (b.acao === "criar") {
      if (await tardeCombinado(p)) return json({ erro: "passou" }, 409);
      if (!ppPrazo(p)) return json({ erro: "pix" }, 400); // outra lancha com menos de 3 dias: só Pix
      // a ordem anterior pode ter sido paga e a resposta se perdeu (página fechada): confere antes de criar outra
      if (c.order_id) {
        const ant = await pp(`/v2/checkout/orders/${c.order_id}`, undefined, "GET").catch(() => null);
        if (ant?.status === "COMPLETED") return await fechar(ant, c, p, lancha, nome);
      }
      // prazo vencido e o dono subiu o preço (Rodrigo 2026-11-15): só cria a ordem com o valor novo, depois de o cliente concordar
      if (p.prazo_vencido_em) {
        const r = await aceitarPreco(p, String(b.k), b.aceito);
        if (r) return r;
        const y = await carregar(p.id, b.k);
        if (!y) return json({ erro: "link" }, 404);
        ({ c, p } = y);
      }
      // revisão 2026-11-25: data/horário mudado em lancha parceira espera o dono aprovar de novo (o Asaas já barrava; o PayPal não)
      if (!p.sinal_liberado_em) return json({ erro: "espera_dono" }, 409);
      const v = await vaga(p.id, true);
      if (v !== "livre") return json({ erro: v }, 409);
      const o = await pp("/v2/checkout/orders", {
        intent: "CAPTURE",
        purchase_units: [{ reference_id: `PED${p.id}`, custom_id: String(p.id), description: `Búzios Lanchas · ${lancha} · ${dataBR(p.data)}`.slice(0, 127),
          amount: { currency_code: c.moeda, value: Number(c.valor).toFixed(2) } }],
        application_context: { brand_name: "Búzios Lanchas", shipping_preference: "NO_SHIPPING", user_action: "PAY_NOW" },
      });
      await db.from("pagamentos_pp").update({ order_id: o.id, atualizado_em: new Date().toISOString() }).eq("pedido", p.id);
      return json({ id: o.id });
    }

    if (b.acao === "capturar") {
      const oid = String(b.order || "");
      if (!oid || oid !== c.order_id) return json({ erro: "ordem" }, 400);
      // sem liberação (cliente mudou a data e o dono ainda não aprovou): não cobra; se a ordem já foi paga antes, só fecha
      if (!p.sinal_liberado_em) {
        const ant = await pp(`/v2/checkout/orders/${oid}`, undefined, "GET").catch(() => null);
        if (ant?.status === "COMPLETED") return await fechar(ant, c, p, lancha, nome);
        return json({ erro: "espera_dono" }, 409);
      }
      const v = await vaga(p.id, true); // confere de novo antes de cobrar: se outro cliente pagou antes, não cobra nada
      if (v !== "livre") return json({ erro: v }, 409);
      // prazo vencido (Rodrigo 2026-11-15): na hora de cobrar, o pedido volta a valer e o horário do jetski volta para este cliente; se outro pegou, não cobra
      const { error: ev } = await db.from("pedidos").update({ prazo_vencido_em: null }).eq("id", p.id).not("prazo_vencido_em", "is", null);
      if (ev && /JETSKI_/.test(ev.message)) return json({ erro: "jetski" }, 409);
      if (ev) console.error("prazo_vencido_em", p.id, ev.message);
      let o: any;
      try { o = await pp(`/v2/checkout/orders/${oid}/capture`, {}); }
      catch (e) { // já capturada (página recarregada): confere a ordem
        if (!String((e as Error).message).includes("ORDER_ALREADY_CAPTURED")) throw e;
        o = await pp(`/v2/checkout/orders/${oid}`, undefined, "GET");
      }
      return await fechar(o, c, p, lancha, nome);
    }
    return json({ erro: "acao" }, 400);
  } catch (e) {
    console.error(e);
    const m = String((e as Error)?.message || e);
    return json({ erro: m === "sem_chaves" ? "sem_chaves" : "falhou", detalhe: m.slice(0, 200) }, 500);
  }
});

// confere a ordem paga no PayPal e registra: valor, moeda e pedido têm de bater; PENDING (em análise no PayPal) avisa o administrador
async function fechar(o: any, c: any, p: any, lancha: string, nome: string) {
  const cap = o?.purchase_units?.[0]?.payments?.captures?.[0];
  const bate = cap && cap.amount?.currency_code === c.moeda && Math.abs(Number(cap.amount?.value) - Number(c.valor)) < 0.005 && o?.purchase_units?.[0]?.custom_id === String(p.id);
  if (bate && cap.status === "PENDING") {
    console.error("captura pendente", p.id, cap.status_details?.reason);
    // registra a captura em análise: a data fica segurada e o robô de 10 em 10 minutos confere quando o PayPal liberar
    const { data: ja } = await db.from("pagamentos_pp").select("captura").eq("pedido", p.id).maybeSingle();
    if (ja?.captura === cap.id) return json({ erro: "pendente" }, 202); // já avisado
    await db.from("pagamentos_pp").update({ captura: cap.id, atualizado_em: new Date().toISOString() }).eq("pedido", p.id).is("pago_em", null);
    await pushAdmins({ title: "Pagamento PayPal em análise ⏳", body: `${nome || "Cliente"} pagou o sinal da ${lancha} (${dataBR(p.data)}), mas o PayPal deixou em análise (${cap.status_details?.reason || "PENDING"}). A data fica segurada e, quando o PayPal liberar, a reserva se confirma sozinha.` }, `pppend-${p.id}`).catch(e => console.error(e));
    return json({ erro: "pendente" }, 202);
  }
  const okVal = bate && cap.status === "COMPLETED";
  if (!okVal) { console.error("captura não confere", JSON.stringify(o).slice(0, 800)); return json({ erro: "captura", status: cap?.status || o?.status }, 402); }
  const texto = fmt(c.moeda, +c.valor), agora = new Date().toISOString();
  const { data: marcou } = await db.from("pagamentos_pp").update({ captura: cap.id, pago_em: agora, pago_valor: texto, atualizado_em: agora }).eq("pedido", p.id).is("pago_em", null).select("pedido");
  if (!marcou?.length) { // outra chamada já registrou; se foi outro pagamento (Asaas ou outra captura), é pagamento em dobro
    const { data: r } = await db.from("pagamentos_pp").select("captura").eq("pedido", p.id).maybeSingle();
    if (r?.captura !== cap.id) await pushAdmins({ title: "Pagamento em dobro ⚠️", body: `O pedido ${p.id} (${lancha}, ${dataBR(p.data)}) já estava pago e recebeu também ${texto} pelo PayPal. Estorne um dos pagamentos.` }, `dobro-${p.id}`).catch(e => console.error(e));
    return json({ pago: true });
  }
  const ok = await confirmarSozinho(p.id);
  // chat de atendimento sem aviso de sinal pago (Rodrigo 2026-12-05): o chat fica só para contato de verdade;
  // o pagamento sai por e-mail, celular e WhatsApp
  await avisarAdmins(nome, texto, lancha, p.data, p.id, ok).catch(e => console.error(e));
  // repasse ao dono (Rodrigo 2026-10-25): o dinheiro do PayPal fica na Búzios; avisa na hora para mandar a parte do dono o quanto antes
  const { data: rp } = await db.from("pedidos").select("lancha, repasse_dono").eq("id", p.id).maybeSingle();
  if (rp && +rp.repasse_dono > 0 && rp.lancha !== "miss-bardot") await pushAdmins({ title: `💸 Repasse para o dono: ${brlv(+rp.repasse_dono)}`, body: `Pago pelo PayPal: ${lancha} (${dataBR(p.data)}). Quando o saque do PayPal cair no Asaas, a parte do dono sai sozinha. Está em Usuários › Repasses do PayPal.` }, `rep-${p.id}`).catch(e => console.error(e));
  return json({ pago: true });
}
