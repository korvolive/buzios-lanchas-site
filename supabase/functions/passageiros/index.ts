// Búzios Lanchas: lista de passageiros da AAEB (Rodrigo 30/12/2026). Explicação completa em supabase/sql/2026-12-30_lista-passageiros.sql.
// GET  ?t=<token>                  dados do passeio e a lista já preenchida (página /passageiros/)
// GET  ?pdf=<token_pdf>            o PDF preenchido no modelo da AAEB (botão do WhatsApp do Rodrigo)
// POST { acao: "salvar", t, passageiros: [{nome, doc}] }  (telefone do grupo = quem reservou, automático)   o cliente (ou o Rodrigo) grava a lista; o Rodrigo recebe o PDF
// POST { acao: "rodada" } + x-chave                                  pg_cron a cada 15 min: pede, lembra e avisa o que falta
// POST { acao: "link", bloqueio } + sessão de administrador          cria (se faltar) e devolve os links de um passeio
// deno-lint-ignore-file no-explicit-any
import { createClient } from "npm:@supabase/supabase-js@2.45.4";
import { gerarPdf } from "./pdf.ts";

const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
const CORS = { "access-control-allow-origin": "*", "access-control-allow-headers": "authorization, apikey, content-type, x-client-info", "access-control-allow-methods": "GET, POST, OPTIONS" };
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...CORS, "content-type": "application/json" } });
const SITE = "https://www.lanchaembuzios.com.br";
const FN = "https://sqoperylsqcbcjpcrlnp.supabase.co/functions/v1/passageiros";
const D360 = "https://waba-v2.360dialog.io";
const ES_DDI = ["34", "51", "52", "53", "54", "56", "57", "58", "502", "503", "504", "505", "506", "507", "591", "593", "595", "598"];
const PT_DDI = ["351", "244", "258", "238", "245", "239", "670"];
const LC: Record<string, string> = { pt: "pt_BR", en: "en", es: "es" };
const INI: Record<string, number> = { manha: 10, tarde: 14, dia: 10, noite: 22 };
const um = (x: any) => Array.isArray(x) ? x[0] : x;
const dataBR = (d: string) => d.split("-").reverse().join("/");
// data na língua do cliente: em inglês MM/DD/AAAA (igual ao exemplo do modelo EN)
const dataL = (d: string, l: string) => l === "en" ? (([a, m, dd]) => `${m}/${dd}/${a}`)(d.split("-")) : dataBR(d);
const semAcento = (s: string) => String(s || "").normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase();
const primeiroNome = (s: unknown) => String(s || "").trim().split(/\s+/)[0] || "";
const agoraBR = () => { const a = new Date(Date.now() - 3 * 3600e3); return { hoje: a.toISOString().slice(0, 10), amanha: new Date(a.getTime() + 864e5).toISOString().slice(0, 10), hora: a.getUTCHours() + a.getUTCMinutes() / 60 }; };

// ---------- números e idioma (mesmas regras do notificar/wa_foto.ts) ----------
function waNum(s: unknown) {
  const r = String(s ?? "").trim();
  let d = r.replace(/\D/g, "");
  if (r.startsWith("+")) return d.length >= 10 && d.length <= 15 ? d : "";
  d = d.replace(/^0+/, "");
  if (/^5555\d{10,11}$/.test(d)) d = d.slice(2);
  if ((d.length === 10 || d.length === 11) && !d.startsWith("55")) d = "55" + d;
  return d.length >= 12 && d.length <= 15 ? d : "";
}
const langCli = (lang: unknown, to: string) => {
  const pt = to.startsWith("55") || PT_DDI.some(d => to.startsWith(d));
  if (to.startsWith("55")) return "pt"; // 31/12 (Tiago): número do Brasil recebe e vê a lista sempre em português
  const l = String(lang || "");
  if (["pt", "en", "es"].includes(l) && !(l === "pt" && !pt)) return l;
  return pt ? "pt" : ES_DDI.some(d => to.startsWith(d)) ? "es" : "en";
};
const telLeg = (t: string) => { const r = String(t || "").trim(), d = r.replace(/\D/g, ""); if (d.length < 8) return r; const fora = r.startsWith("+") && !r.startsWith("+55");
  const br = fora ? "" : d.startsWith("55") && (d.length === 12 || d.length === 13) ? d.slice(2) : (d.length === 10 || d.length === 11) ? d : "";
  return br ? `(${br.slice(0, 2)}) ${br.slice(2, br.length - 4)}-${br.slice(-4)}` : `+${d}`; };
// responsável pela reserva (Rodrigo 30/12): telefone e nome de quem reservou, nunca perguntado ao cliente
const respNome = (c: string) => { const w = nomeArruma(String(c || "").replace(/[^\p{L}\s'\-]/gu, " ")).split(" ").filter(Boolean); return w.length > 2 ? `${w[0]} ${w[w.length - 1]}` : w.join(" "); };
const responsavel = (p: { cliente: string; telefone: string }) => [telLeg(p.telefone), respNome(p.cliente)].filter(Boolean).join(" - ");
const hm = (x: string) => { const [h, m] = String(x).split(":").map(Number); return h + "h" + (m ? String(m).padStart(2, "0") : ""); };
const iniDe = (a: any, horario: string) => a?.hora_ini ? (([h, m]) => h + (m || 0) / 60)(String(a.hora_ini).split(":").map(Number)) : INI[horario] ?? 10;
const saidaDe = (a: any, horario: string) => a?.hora_ini ? hm(String(a.hora_ini)) : `${INI[horario] ?? 10}h`;
const embCurto = (e: string) => String(e || "").replace(/\s*\(.*?\)\s*/g, " ").trim();

// ---------- CPF / documento ----------
function cpfOk(d: string) {
  if (!/^\d{11}$/.test(d) || /^(\d)\1{10}$/.test(d)) return false;
  const dv = (n: number) => { let s = 0; for (let i = 0; i < n; i++) s += +d[i] * (n + 1 - i); const r = (s * 10) % 11; return r === 10 ? 0 : r; };
  return dv(9) === +d[9] && dv(10) === +d[10];
}
// "ana LUÍSA de souza" -> "Ana Luísa de Souza" (de, da, do, dos, das, e ficam minúsculas; Mc/D' e hífen respeitados)
const MINUS = new Set(["de", "da", "do", "das", "dos", "e", "del", "la", "las", "los", "y", "van", "von", "der", "di", "du"]);
function nomeArruma(s: unknown) {
  const t = String(s ?? "").replace(/\s+/g, " ").trim();
  return t.toLocaleLowerCase("pt-BR").split(" ").map((w, i) => i > 0 && MINUS.has(w) ? w
    : w.split(/([\-'])/).map(p => p && !/^[\-']$/.test(p) ? p[0].toLocaleUpperCase("pt-BR") + p.slice(1) : p).join("")).join(" ");
}
// devolve o documento arrumado, "" (vazio) ou null (inválido)
function docArruma(s: unknown): string | null {
  let t = String(s ?? "").trim().replace(/\s+/g, " ");
  if (!t) return "";
  // Rodrigo 31/12 (Diovani): criança não tem CPF; vai como "Criança, 6 anos" (0 a 17)
  const cri = t.match(/^crian[cç]a\b[\s,:]*(?:(\d{1,2})\s*(?:anos?)?)?$/i);
  if (cri) return !cri[1] ? "Criança" : +cri[1] <= 17 ? `Criança, ${+cri[1]} ${+cri[1] === 1 ? "ano" : "anos"}` : null;
  // Rodrigo 31/12: o cliente escolhe o tipo (CPF, passaporte ou DNI) e a página manda "Passaporte X" / "DNI X";
  // sem tipo, vale o formato (11 números = CPF). Nunca data (30/12). Rótulo igual ao do banco (doc_rotulado)
  const m = t.match(/^(DNI|PAS+APORTE|PASAPORTE|PASSPORT|CPF)[\s:]*/i);
  const tipo = m ? (/^dni/i.test(m[1]) ? "dni" : /^cpf/i.test(m[1]) ? "cpf" : "pas") : "";
  if (m) t = t.slice(m[0].length).trim();
  if (!t || t.length > 30 || !/^[\p{L}\p{N} .\-]+$/u.test(t)) return null;
  if (/^\d{1,2}[ .\-]\d{1,2}[ .\-]\d{2,4}$/.test(t)) return null; // data, não documento
  const n = t.replace(/[ .\-]/g, "").toUpperCase();
  const cpf = () => /^\d{11}$/.test(n) && cpfOk(n) ? `${n.slice(0, 3)}.${n.slice(3, 6)}.${n.slice(6, 9)}-${n.slice(9)}` : null;
  if (tipo === "cpf" || (!tipo && /^\d{11}$/.test(n))) return cpf();
  if (n.length === 8 && /^(0[1-9]|[12]\d|3[01])(0[1-9]|1[0-2])(19|20)\d\d$/.test(n)) return null; // data ddmmaaaa
  if (!/\d/.test(n)) return null;
  if (!tipo && /^\d{3}\.\d{3}\.\d{3}$/.test(t)) return null; // CPF sem os 2 últimos dígitos
  const tp = tipo || (/^\d+$/.test(n) ? "dni" : "pas");
  if (!/^[A-Z0-9]+$/.test(n) || n.length > 15 || n.length < (tp === "pas" ? 5 : 6)) return null;
  return (tp === "dni" ? "DNI " : "Passaporte ") + n;
}

// ---------- WhatsApp oficial (modelos de Utilidade) ----------
type Modelo = { txt: Record<string, string>; ex: Record<string, string[]>; botao?: { texto: Record<string, string>; url: string; ex: string } };
const MODELOS: Record<string, Modelo> = {
  passageiros_pedido: {
    txt: {
      pt_BR: "Olá, {{1}}! Para o seu passeio na {{2}} em {{3}}, com embarque no {{4}}, precisamos da lista de passageiros que fica na lancha no dia: nome completo e CPF (ou passaporte) de cada pessoa a bordo. É uma exigência para os passeios que saem desse píer. Preencha pelo botão abaixo, leva menos de 2 minutos.",
      en: "Hi {{1}}! For your tour on {{2}} on {{3}}, boarding at {{4}}, we need the passenger list that stays on the boat that day: full name and ID (CPF for Brazilians, passport for foreigners) of each person on board. It is required for tours leaving from this pier. Fill it in with the button below, it takes less than 2 minutes.",
      es: "¡Hola, {{1}}! Para tu paseo en {{2}} el {{3}}, con embarque en {{4}}, necesitamos la lista de pasajeros que queda en la lancha ese día: nombre completo y documento (CPF para brasileños, pasaporte o DNI para extranjeros) de cada persona a bordo. Es una exigencia para los paseos que salen de este muelle. Complétala con el botón de abajo, lleva menos de 2 minutos.",
    },
    ex: { pt_BR: ["Ana", "Miss Bardot", "31/12/2026", "Porto Veleiro"], en: ["Ana", "Miss Bardot", "12/31/2026", "Porto Veleiro"], es: ["Ana", "Miss Bardot", "31/12/2026", "Porto Veleiro"] },
    botao: { texto: { pt_BR: "Preencher a lista", en: "Fill in the list", es: "Completar la lista" }, url: `${SITE}/passageiros/?{{1}}`, ex: `${SITE}/passageiros/?t=3f2b6c1e8d4a4b7e9c0d1e2f3a4b5c6d` },
  },
  passageiros_lembrete: {
    txt: {
      pt_BR: "Olá, {{1}}! Ainda falta a lista de passageiros do seu passeio de hoje ({{2}}) na {{3}}, com embarque no {{4}}. Preencha pelo botão abaixo antes de sair, assim o embarque é rápido.",
      en: "Hi {{1}}! The passenger list for your tour today ({{2}}) on {{3}}, boarding at {{4}}, is still missing. Please fill it in with the button below before you leave, so boarding is quick.",
      es: "¡Hola, {{1}}! Todavía falta la lista de pasajeros de tu paseo de hoy ({{2}}) en {{3}}, con embarque en {{4}}. Complétala con el botón de abajo antes de salir, así el embarque es rápido.",
    },
    ex: { pt_BR: ["Ana", "31/12/2026", "Miss Bardot", "Porto Veleiro"], en: ["Ana", "12/31/2026", "Miss Bardot", "Porto Veleiro"], es: ["Ana", "31/12/2026", "Miss Bardot", "Porto Veleiro"] },
    botao: { texto: { pt_BR: "Preencher a lista", en: "Fill in the list", es: "Completar la lista" }, url: `${SITE}/passageiros/?{{1}}`, ex: `${SITE}/passageiros/?t=3f2b6c1e8d4a4b7e9c0d1e2f3a4b5c6d` },
  },
  // Rodrigo 30/12: a lista tem que estar pronta na véspera (ele leva a folha impressa à lancha); insiste no fim da tarde e à noite
  passageiros_vespera: {
    txt: {
      pt_BR: "Olá, {{1}}! Ainda falta a lista de passageiros do seu passeio de amanhã ({{2}}) na {{3}}, com embarque no {{4}}. Ela precisa ficar pronta hoje para ser impressa e levada a bordo. É rápido, toque no botão abaixo.",
      en: "Hi {{1}}! The passenger list for your tour tomorrow ({{2}}) on {{3}}, boarding at {{4}}, is still missing. It needs to be ready today so it can be printed and taken on board. It's quick, tap the button below.",
      es: "¡Hola, {{1}}! Todavía falta la lista de pasajeros de tu paseo de mañana ({{2}}) en {{3}}, con embarque en {{4}}. Tiene que estar lista hoy para imprimirla y llevarla a bordo. Es rápido, toca el botón de abajo.",
    },
    ex: { pt_BR: ["Ana", "31/12/2026", "Miss Bardot", "Porto Veleiro"], en: ["Ana", "12/31/2026", "Miss Bardot", "Porto Veleiro"], es: ["Ana", "31/12/2026", "Miss Bardot", "Porto Veleiro"] },
    botao: { texto: { pt_BR: "Preencher a lista", en: "Fill in the list", es: "Completar la lista" }, url: `${SITE}/passageiros/?{{1}}`, ex: `${SITE}/passageiros/?t=3f2b6c1e8d4a4b7e9c0d1e2f3a4b5c6d` },
  },
  passageiros_pdf_adm: {
    txt: { pt_BR: "Lista de passageiros {{1}}: {{2}}, {{3}}, saída {{4}}, embarque {{5}}. Total a bordo com o comandante: {{6}}. Toque no botão para abrir o PDF e imprimir." },
    ex: { pt_BR: ["pronta", "Miss Bardot", "31/12/2026", "10h", "Porto Veleiro", "12"] },
    botao: { texto: { pt_BR: "Abrir o PDF" }, url: `${FN}?pdf={{1}}`, ex: `${FN}?pdf=3f2b6c1e8d4a4b7e9c0d1e2f3a4b5c6d` },
  },
  // lanchas parceiras (Rodrigo 30/12): quem imprime é o dono, que já tem a folha; recebe só os nomes, sem PDF
  passageiros_nomes_dono: {
    txt: { pt_BR: "Lista de passageiros {{1}}: {{2}}, {{3}}, saída {{4}}, embarque {{5}} ({{6}}). Passageiros: {{7}}. Passe para a folha da lista de passageiros que vai a bordo." },
    ex: { pt_BR: ["do cliente", "Midas", "31/12/2026", "10h", "Píer do Golfinho", "8 pessoas a bordo com o comandante", "1) Ana Souza, 529.982.247-25; 2) João Pedro Martins, 111.444.777-35; 3) John Smith, AB123456"] },
  },
  // Rodrigo 30/12 ("manda a lista organizada"): o parâmetro do modelo não aceita quebra de linha, então o dono recebe o resumo e um botão
  // que abre a lista organizada, um passageiro por linha (GET ?lista=)
  passageiros_lista_dono: {
    txt: { pt_BR: "Lista de passageiros {{1}}: {{2}}, {{3}}, saída {{4}}, embarque {{5}}. Total a bordo com o comandante: {{6}}. Toque no botão para ver a lista organizada, um passageiro por linha, com nome e documento." },
    ex: { pt_BR: ["do cliente", "Spartana", "31/12/2026", "10h", "Píer do Golfinho", "11"] },
    botao: { texto: { pt_BR: "Ver a lista" }, url: `${FN}?lista={{1}}`, ex: `${FN}?lista=3f2b6c1e8d4a4b7e9c0d1e2f3a4b5c6d` },
  },
  // Rodrigo 30/12 (tarde): o dono também recebe o PDF já com os passageiros, para imprimir; o comandante fica em branco
  // (pode ser outro marinheiro no dia, ele preenche no embarque). Até a Meta aprovar, segue a lista em texto (passageiros_lista_dono)
  // Rodrigo 30/12: são 2 vias (uma para a Marinha, outra fica com o marinheiro na lancha)
  passageiros_pdf_dono_2vias: {
    txt: { pt_BR: "Lista de passageiros {{1}}: {{2}}, {{3}}, saída {{4}}, embarque {{5}}. Passageiros: {{6}}. Imprima 2 vias: uma fica com a Marinha e a outra com o marinheiro na lancha. A linha do comandante fica em branco para preencher no embarque. Toque no botão para abrir o PDF." },
    ex: { pt_BR: ["do cliente", "Spartana", "31/12/2026", "10h", "Píer do Golfinho", "10"] },
    botao: { texto: { pt_BR: "Abrir o PDF" }, url: `${FN}?pdf={{1}}`, ex: `${FN}?pdf=3f2b6c1e8d4a4b7e9c0d1e2f3a4b5c6d` },
  },
  passageiros_falta_adm: {
    txt: { pt_BR: "Lista de passageiros ainda não enviada: {{1}}, {{2}}, saída {{3}}, embarque {{4}}. Cliente: {{5}}. Se ele mandar os nomes pelo WhatsApp, toque no botão para preencher e receber o PDF." },
    ex: { pt_BR: ["Miss Bardot", "31/12/2026", "10h", "Porto Veleiro", "Ana Souza, (21) 99999-0000"] },
    botao: { texto: { pt_BR: "Preencher a lista" }, url: `${SITE}/passageiros/?{{1}}`, ex: `${SITE}/passageiros/?t=3f2b6c1e8d4a4b7e9c0d1e2f3a4b5c6d` },
  },
};
const limpa = (t: unknown, lim = 200) => String(t || "-").replace(/\s*\n+\s*/g, " ").replace(/\t/g, " ").replace(/ {4,}/g, "   ").slice(0, lim);
let chave: string | null = null, lista: any[] | null = null;
async function d360() {
  if (chave !== null) return chave;
  chave = Deno.env.get("D360_API_KEY") || String((await db.from("segredos_app").select("valor").eq("nome", "D360_API_KEY").maybeSingle()).data?.valor || "");
  return chave;
}
async function modelos() {
  if (lista) return lista;
  const k = await d360(); if (!k) return null;
  const r = await fetch(`${D360}/v1/configs/templates?limit=1000`, { headers: { "D360-API-KEY": k } });
  if (!r.ok) { console.error("modelos", r.status); return null; }
  const j = await r.json().catch(() => ({}));
  return (lista = (j.waba_templates || j.data || []) as any[]);
}
// cria na Meta os modelos que faltam (no máximo 1 tentativa a cada 6 h)
async function garantirModelos() {
  const ts = await modelos(); if (!ts) return { erro: "sem lista" };
  const cfg = (await db.from("passageiros_config").select("modelo_em").eq("id", 1).maybeSingle()).data;
  const faltam = Object.entries(MODELOS).flatMap(([n, m]) => Object.keys(m.txt).filter(lc => !ts.some(t => t?.name === n && String(t.language) === lc)).map(lc => [n, lc]));
  if (!faltam.length) return { criados: [] };
  if (cfg?.modelo_em && Date.parse(cfg.modelo_em) > Date.now() - 6 * 3600e3) return { espera: faltam.length };
  await db.from("passageiros_config").update({ modelo_em: new Date().toISOString() }).eq("id", 1);
  const k = await d360(), criados: string[] = [];
  for (const [nome, lc] of faltam) {
    const m = MODELOS[nome];
    const comp: any[] = [{ type: "BODY", text: m.txt[lc], example: { body_text: [m.ex[lc]] } }];
    if (m.botao) comp.push({ type: "BUTTONS", buttons: [{ type: "URL", text: m.botao.texto[lc] || m.botao.texto.pt_BR, url: m.botao.url, example: [m.botao.ex] }] });
    const c = await fetch(`${D360}/v1/configs/templates`, { method: "POST", headers: { "D360-API-KEY": k, "content-type": "application/json" },
      body: JSON.stringify({ name: nome, category: "UTILITY", language: lc, components: comp }) });
    const t = c.ok ? "" : (await c.text()).slice(0, 300);
    console.log("modelo criado", nome, lc, c.status, t);
    criados.push(`${nome}/${lc}:${c.status}${t ? " " + t : ""}`);
  }
  lista = null;
  return { criados };
}
async function aprovado(nome: string, lc: string) {
  const ts = await modelos();
  return !!ts?.some(t => t?.name === nome && String(t.language) === lc && String(t.status).toLowerCase() === "approved");
}
// manda o modelo; devolve "ok" ou o motivo (sem_numero, sem_chave, sem_modelo, falhou)
async function enviar(para: unknown, nome: string, l: string, pars: string[], urlVar?: string, lim = 200) {
  const to = waNum(para); if (!to) return "sem_numero";
  if (!(await d360())) return "sem_chave";
  const lc = LC[l] || "pt_BR", usa = MODELOS[nome].txt[lc] ? lc : "pt_BR";
  if (!(await aprovado(nome, usa))) return "sem_modelo";
  const comp: any[] = [{ type: "body", parameters: pars.map(t => ({ type: "text", text: limpa(t, lim) })) }];
  if (urlVar) comp.push({ type: "button", sub_type: "url", index: "0", parameters: [{ type: "text", text: urlVar }] });
  const r = await fetch(`${D360}/messages`, { method: "POST", headers: { "D360-API-KEY": chave!, "content-type": "application/json" },
    body: JSON.stringify({ messaging_product: "whatsapp", recipient_type: "individual", to, type: "template", template: { name: nome, language: { code: usa }, components: comp } }) });
  if (!r.ok) { console.error("envio falhou", nome, r.status, (await r.text()).slice(0, 300)); return "falhou"; }
  return "ok";
}
async function rodrigoWa() {
  const c = (await db.from("passageiros_config").select("rodrigo_wa").eq("id", 1).maybeSingle()).data?.rodrigo_wa;
  return c || String((await db.from("segredos_app").select("valor").eq("nome", "ALERTA_WA").maybeSingle()).data?.valor || "");
}

// ---------- dados do passeio ----------
type Passeio = { slug: string; lancha: string; data: string; horario: string; saida: string; ini: number; embarque: string; pessoas: number | null; cliente: string; telefone: string; comandante: string; comandanteDoc: string; lang: string; fim: string };
async function passeioDe(L: any): Promise<Passeio | null> {
  if (!L.bloqueio_id) { // lista de teste (viagem fictícia)
    const t = L.teste || {};
    return { slug: t.slug || "teste", lancha: t.lancha || "Lancha Teste", data: t.data || agoraBR().amanha, horario: t.horario || "manha", saida: t.saida || "10h", ini: 10, embarque: t.embarque || "Porto Veleiro (Praia dos Ossos)",
      pessoas: t.pessoas || 4, cliente: t.cliente || "Cliente Teste", telefone: t.telefone || "", comandante: t.comandante || "", comandanteDoc: t.comandante_doc || "", lang: t.lang || "pt", fim: t.data || agoraBR().amanha };
  }
  const { data: b } = await db.from("bloqueios").select("id, lancha, data, horario, anotacoes(cliente, telefone, pessoas, embarque, hora_ini, hora_fim, marinheiro, cliente_conta)").eq("id", L.bloqueio_id).maybeSingle();
  if (!b) return null;
  const a = um(b.anotacoes) || {};
  const nome = (await db.from("lanchas").select("nome").eq("slug", b.lancha).maybeSingle()).data?.nome || b.lancha;
  // comandante = marinheiro escalado no passeio; sem escala, o fixo da lancha. Nome completo e CPF da conta Asaas dele
  // (conferidos pelo Asaas) ou da chave Pix do tipo CPF; sem isso, só o nome do cadastro (Rodrigo 30/12: Jhonatan na Miss Bardot)
  let cmd = "", cmdDoc = "", cmdId: string | null = a.marinheiro || null;
  if (cmdId) cmd = (await db.from("marinheiros").select("nome").eq("user_id", cmdId).eq("lancha", b.lancha).maybeSingle()).data?.nome
    || (await db.from("freelancers").select("nome").eq("user_id", cmdId).maybeSingle()).data?.nome || "";
  if (!cmd) { const fx = (await db.from("marinheiros").select("user_id, nome").eq("lancha", b.lancha).eq("fixo", true).limit(1).maybeSingle()).data; cmd = fx?.nome || ""; cmdId = fx?.user_id || null; }
  if (cmdId) {
    const ac = (await db.from("asaas_contas").select("nome, cpf_cnpj").eq("user_id", cmdId).maybeSingle()).data;
    const d = String(ac?.cpf_cnpj || "").replace(/\D/g, "");
    if (d.length === 11) { cmdDoc = docArruma(d) || ""; if (String(ac?.nome || "").trim().split(/\s+/).length >= 2) cmd = nomeArruma(ac!.nome); }
    if (!cmdDoc) { const v = (await db.from("vendedores").select("pix_tipo, pix_chave").eq("user_id", cmdId).maybeSingle()).data;
      if (String(v?.pix_tipo || "").toLowerCase() === "cpf") cmdDoc = docArruma(String(v?.pix_chave || "").replace(/\D/g, "")) || ""; }
  }
  const to = waNum(a.telefone);
  let lang = "pt";
  if (to) { let ml: unknown = null; if (a.cliente_conta) ml = (await db.auth.admin.getUserById(a.cliente_conta)).data?.user?.user_metadata?.lang; lang = langCli(ml, to); }
  return { slug: b.lancha, lancha: nome, data: b.data, horario: b.horario, saida: saidaDe(a, b.horario), ini: iniDe(a, b.horario), embarque: a.embarque || "", pessoas: a.pessoas || null,
    cliente: a.cliente || "", telefone: a.telefone || "", comandante: String(cmd || "").trim(), comandanteDoc: cmdDoc, lang, fim: b.data };
}

// ---------- avisa quem imprime ----------
// Miss Bardot (lancha da Búzios): o Rodrigo recebe o PDF pronto para imprimir.
// Lanchas parceiras (Rodrigo 30/12): o dono recebe os nomes (sem PDF) e preenche a folha que já tem; o botão abre a lista organizada.
const MB = "miss-bardot";
async function donosWa(slug: string) {
  const { data: ds } = await db.from("donos").select("user_id").eq("lancha", slug);
  const ids = (ds || []).map(d => d.user_id); if (!ids.length) return [];
  const { data: ps } = await db.from("perfis").select("telefone").in("user_id", ids);
  return [...new Set((ps || []).map(p => waNum(p.telefone)).filter(Boolean))];
}
async function avisarLista(L: any, p: Passeio, atualizada: boolean) {
  if (!L.bloqueio_id && !L.teste?.avisar) return "teste";
  const ps = L.passageiros || [], total = ps.length + 1, emb = embCurto(p.embarque) || "-";
  let r = "";
  if (p.slug === MB || (!L.bloqueio_id && L.teste?.mb)) {
    r = await enviar(await rodrigoWa(), "passageiros_pdf_adm", "pt", [atualizada ? "atualizada" : "pronta", p.lancha, dataBR(p.data), p.saida, emb, String(total)], L.token_pdf);
  } else {
    const tels = L.bloqueio_id ? await donosWa(p.slug) : [String(L.teste?.dono_wa || "")].filter(Boolean);
    if (!tels.length) r = "sem_numero";
    for (const to of tels) {
      r = await enviar(to, "passageiros_pdf_dono_2vias", "pt", [atualizada ? "atualizada" : "do cliente", p.lancha, dataBR(p.data), p.saida, emb, String(ps.length)], L.token_pdf);
      // dono que já recebeu a lista em texto (reenvio do PDF, Rodrigo 30/12) espera a Meta aprovar o modelo do PDF
      if (r === "sem_modelo" && !L.pdf_enviado_em) r = await enviar(to, "passageiros_lista_dono", "pt", [atualizada ? "atualizada" : "do cliente", p.lancha, dataBR(p.data), p.saida, emb, String(total)], L.token_pdf);
      if (r !== "ok") break;
    }
  }
  if (r === "ok") await db.from("listas_passageiros").update({ pdf_enviado_em: new Date().toISOString(), pdf_pendente: false }).eq("id", L.id);
  else { console.error("aviso lista", L.id, r); if (r !== "sem_numero") await db.from("listas_passageiros").update({ pdf_pendente: true }).eq("id", L.id); }
  return r;
}

async function cfg() { return (await db.from("passageiros_config").select("*").eq("id", 1).maybeSingle()).data || { ativo: false, embarques: [] }; }
const precisa = (emb: string, termos: string[]) => { const e = semAcento(emb); return !!e && termos.some(t => e.includes(semAcento(t))); };

// ---------- rodada (pg_cron) ----------
async function rodada() {
  const c = await cfg(); const out: any = { pedidos: 0, lembretes: 0, faltas: 0, pdfs: 0, apagadas: 0, modelos: null };
  out.modelos = await garantirModelos().catch(e => ({ erro: String(e) }));
  if (!c.ativo) return { ...out, ativo: false };
  const { hoje, amanha, hora } = agoraBR();
  const acordado = hora >= 7 && hora < 22;
  // Rodrigo 30/12: "o ideal é preencher junto com a reserva, depois de pagar": pede assim que o sinal cai, para qualquer data futura
  const ate = new Date(Date.parse(hoje + "T12:00:00Z") + 400 * 86400e3).toISOString().slice(0, 10);
  const { data: bs, error } = await db.from("bloqueios").select("id, lancha, data, horario, anotacoes(origem, cliente, telefone, embarque, hora_ini, valor, sinal), realizados(aconteceu)").gte("data", hoje).lte("data", ate);
  if (error) { console.error("rodada", error.message); return { ...out, erro: error.message }; }
  const alvos = (bs || []).filter(b => {
    const a = um(b.anotacoes);
    if (!a || a.origem !== "buzios" || um(b.realizados)) return false;
    if (+a.valor > 0 && a.sinal !== null && a.sinal !== "" && +a.sinal === 0) return false; // pré-reserva sem sinal: ainda não fechou
    return precisa(a.embarque, c.embarques || []);
  });
  if (alvos.length) await db.from("listas_passageiros").upsert(alvos.map(b => ({ bloqueio_id: b.id })), { onConflict: "bloqueio_id", ignoreDuplicates: true });
  const { data: Ls } = alvos.length ? await db.from("listas_passageiros").select("*").in("bloqueio_id", alvos.map(b => b.id)) : { data: [] as any[] };
  const marca = async (id: number, campo: string) => ((await db.from("listas_passageiros").update({ [campo]: new Date().toISOString() }).eq("id", id).is(campo, null).select("id")).data || []).length > 0;
  for (const L of Ls || []) {
    // lista com nomes (já enviada, ou reaberta só para corrigir um documento) nunca recebe pedido nem lembrete (caso Kaique 30/12)
    if (L.preenchida_em || (L.passageiros || []).length) continue;
    const b = alvos.find(x => x.id === L.bloqueio_id)!, a = um(b.anotacoes);
    const ini = iniDe(a, b.horario);
    const nome = primeiroNome(a.cliente);
    const deHoje = b.data === hoje;
    // 1) pedido: logo depois do pagamento (rodada de 15 min), qualquer data futura; passeio de hoje até 45 min antes
    if (!L.pedida_em && acordado && (b.data > hoje || (deHoje && hora < ini - 0.75))) {
      if (!(await marca(L.id, "pedida_em"))) continue;
      const p = (await passeioDe(L))!;
      const ola = nome || ({ pt: "tudo bem", en: "there", es: "cliente" } as Record<string, string>)[p.lang];
      const r = await enviar(p.telefone, "passageiros_pedido", p.lang, [ola, p.lancha, dataL(p.data, p.lang), embCurto(p.embarque)], `t=${L.token}`);
      await db.from("listas_passageiros").update({ pedida_status: r }).eq("id", L.id);
      if (r === "sem_modelo") await db.from("listas_passageiros").update({ pedida_em: null }).eq("id", L.id); // tenta de novo quando a Meta aprovar
      if (r === "ok") out.pedidos++;
      continue;
    }
    // 1b) véspera (Rodrigo 30/12: "preencham pelo menos um dia antes"): insiste às 10h e às 18h da véspera (horário perdido não acumula),
    // com pelo menos 1h30 desde o último contato; enquanto a Meta não aprova o modelo da véspera, repete o pedido
    const ultimo = Math.max(Date.parse(L.pedida_em || "") || 0, Date.parse(L.insistida_em || "") || 0);
    const vez = L.insistencias || 0, slots = [10, 18].filter(h => hora >= h).length;
    if (L.pedida_em && L.pedida_status === "ok" && b.data === amanha && vez < slots && hora < 22 && ultimo < Date.now() - 1.5 * 3600e3) {
      const { data: ok } = await db.from("listas_passageiros").update({ insistida_em: new Date().toISOString(), insistencias: slots }).eq("id", L.id).eq("insistencias", vez).is("preenchida_em", null).select("id");
      if (!ok?.length) continue;
      const p = (await passeioDe(L))!;
      const ola = nome || ({ pt: "tudo bem", en: "there", es: "cliente" } as Record<string, string>)[p.lang];
      let r = await enviar(p.telefone, "passageiros_vespera", p.lang, [ola, dataL(p.data, p.lang), p.lancha, embCurto(p.embarque)], `t=${L.token}`);
      if (r === "sem_modelo") r = await enviar(p.telefone, "passageiros_pedido", p.lang, [ola, p.lancha, dataL(p.data, p.lang), embCurto(p.embarque)], `t=${L.token}`);
      if (r === "ok") out.lembretes++; else console.error("vespera", L.id, r);
      continue;
    }
    // 1c) Miss Bardot: às 20h da véspera, se ainda falta, o Rodrigo fica sabendo (ele leva a folha à lancha)
    if (b.lancha === MB && !L.falta_vespera_em && b.data === amanha && hora >= 20 && hora < 22) {
      const { data: ok } = await db.from("listas_passageiros").update({ falta_vespera_em: new Date().toISOString() }).eq("id", L.id).is("falta_vespera_em", null).select("id");
      if (!ok?.length) continue;
      const p = (await passeioDe(L))!;
      const r = await enviar(await rodrigoWa(), "passageiros_falta_adm", "pt", [p.lancha, dataBR(p.data), p.saida, embCurto(p.embarque) || "-", [p.cliente || "-", telLeg(p.telefone)].filter(Boolean).join(", ")], `t=${L.token}`);
      if (r === "ok") out.faltas++; else console.error("falta vespera", L.id, r);
      continue;
    }
    // 2) lembrete no dia: ~3 h antes, se o pedido saiu há mais de 2 h
    if (L.pedida_em && L.pedida_status === "ok" && !L.lembrete_em && deHoje && hora >= 7 && hora >= ini - 3 && hora < ini - 1 && Date.parse(L.pedida_em) < Date.now() - 2 * 3600e3) {
      if (!(await marca(L.id, "lembrete_em"))) continue;
      const p = (await passeioDe(L))!;
      const ola = nome || ({ pt: "tudo bem", en: "there", es: "cliente" } as Record<string, string>)[p.lang];
      const r = await enviar(p.telefone, "passageiros_lembrete", p.lang, [ola, dataL(p.data, p.lang), p.lancha, embCurto(p.embarque)], `t=${L.token}`);
      if (r === "ok") out.lembretes++; else console.error("lembrete", L.id, r);
      continue;
    }
    // 3) ~1 h antes e ainda sem lista: o Rodrigo fica sabendo, com o link para preencher
    // (só Miss Bardot: nas parceiras o dono preenche à mão no embarque)
    if (b.lancha === MB && !L.falta_avisada_em && deHoje && hora >= Math.max(7, ini - 1.25) && hora < ini) {
      if (!(await marca(L.id, "falta_avisada_em"))) continue;
      const p = (await passeioDe(L))!;
      const r = await enviar(await rodrigoWa(), "passageiros_falta_adm", "pt", [p.lancha, dataBR(p.data), p.saida, embCurto(p.embarque) || "-", [p.cliente || "-", telLeg(p.telefone)].filter(Boolean).join(", ")], `t=${L.token}`);
      if (r === "ok") out.faltas++; else { console.error("falta", L.id, r); if (r === "sem_modelo") await db.from("listas_passageiros").update({ falta_avisada_em: null }).eq("id", L.id); }
    }
  }
  // PDF corrigido várias vezes seguidas: manda a última versão depois de 3 min sem mudança
  const { data: pend } = await db.from("listas_passageiros").select("*").eq("pdf_pendente", true).lt("atualizada_em", new Date(Date.now() - 3 * 60e3).toISOString()).limit(20);
  for (const L of pend || []) { if (L.pdf_enviado_em && !acordado) continue; const p = await passeioDe(L); if (p && p.data >= hoje && (await avisarLista(L, p, !!L.pdf_enviado_em)) === "ok") out.pdfs++; }
  // LGPD: nomes e documentos saem 30 dias depois do passeio
  const corte = new Date(Date.now() - 33 * 864e5).toISOString().slice(0, 10);
  const { data: velhas } = await db.from("listas_passageiros").select("id, bloqueio_id, bloqueios!inner(data)").is("apagada_em", null).lt("bloqueios.data", corte).limit(200);
  if (velhas?.length) {
    await db.from("listas_passageiros").update({ passageiros: [], telefone_grupo: null, apagada_em: new Date().toISOString(), pdf_pendente: false }).in("id", velhas.map(v => v.id));
    out.apagadas = velhas.length;
  }
  return out;
}

// ---------- servidor ----------
Deno.serve(async req => {
  if (req.method === "OPTIONS") return new Response(null, { headers: CORS });
  lista = null; // a aprovação dos modelos muda: lê de novo a cada chamada
  try {
    const url = new URL(req.url);
    if (req.method === "GET") {
      // tela de pagamento (Rodrigo 30/12: "preencher junto com a reserva, depois de pagar"): com o link do pagamento (p + k),
      // devolve o link da lista quando o passeio pago embarca num lugar que exige lista
      const pp = Number(url.searchParams.get("pedido") || 0), pk = url.searchParams.get("k") || "";
      if (pp) {
        if (!/^[0-9a-f-]{36}$/i.test(pk)) return json({ erro: "link" }, 404);
        const { data: c } = await db.from("pagamentos_pp").select("pedido").eq("pedido", pp).eq("token", pk).maybeSingle();
        if (!c) return json({ erro: "link" }, 404);
        const { data: pe } = await db.from("pedidos").select("bloqueio_id").eq("id", pp).maybeSingle();
        const cf = await cfg();
        if (!cf.ativo || !pe?.bloqueio_id) return json({ lista: false });
        const { data: b } = await db.from("bloqueios").select("id, data, anotacoes(origem, embarque, valor, sinal)").eq("id", pe.bloqueio_id).maybeSingle();
        const a = um(b?.anotacoes);
        if (!b || !a || b.data < agoraBR().hoje || !precisa(a.embarque, cf.embarques || [])) return json({ lista: false });
        if (+a.valor > 0 && !(+a.sinal > 0)) return json({ lista: false, espera: true }); // ainda não confirmou o pagamento
        await db.from("listas_passageiros").upsert({ bloqueio_id: b.id }, { onConflict: "bloqueio_id", ignoreDuplicates: true });
        const { data: L } = await db.from("listas_passageiros").select("token, preenchida_em, passageiros").eq("bloqueio_id", b.id).maybeSingle();
        if (!L) return json({ lista: false });
        return json({ lista: true, t: L.token, preenchida: !!L.preenchida_em, n: (L.passageiros || []).length });
      }
      const tp = url.searchParams.get("pdf"), t = url.searchParams.get("t");
      if (tp) {
        if (!/^[a-f0-9]{32}$/.test(tp)) return json({ erro: "link" }, 404);
        const { data: L } = await db.from("listas_passageiros").select("*").eq("token_pdf", tp).maybeSingle();
        if (!L || L.apagada_em) return new Response("Lista não encontrada ou já apagada.", { status: 404, headers: { ...CORS, "content-type": "text/plain; charset=utf-8" } });
        const p = await passeioDe(L); if (!p) return json({ erro: "passeio" }, 404);
        const mbPdf = p.slug === MB || (!L.bloqueio_id && !!L.teste?.mb); // parceira: comandante em branco, o dono preenche no embarque
        const pdf = await gerarPdf({ embarcacao: p.lancha, data: p.data, saida: p.saida, telefone: responsavel(p), ...(mbPdf ? { comandante: p.comandante, comandanteDoc: p.comandanteDoc } : { comandante: "", comandanteDoc: "" }), embarque: embCurto(p.embarque), passageiros: L.passageiros || [] });
        const nomeArq = `${p.data}_lista-passageiros_${semAcento(p.lancha).replace(/[^a-z0-9]+/g, "-")}.pdf`;
        return new Response(pdf as unknown as BodyInit, { headers: { ...CORS, "content-type": "application/pdf", "content-disposition": `inline; filename="${nomeArq}"`, "cache-control": "no-store" } });
      }
      const tl = url.searchParams.get("lista");
      if (tl) { // lista organizada em texto, um passageiro por linha (botão do dono)
        const txt = (s: string, st = 200) => new Response(s, { status: st, headers: { ...CORS, "content-type": "text/plain; charset=utf-8", "cache-control": "no-store" } });
        if (!/^[a-f0-9]{32}$/.test(tl)) return txt("Link inválido.", 404);
        const { data: L } = await db.from("listas_passageiros").select("*").eq("token_pdf", tl).maybeSingle();
        if (!L || L.apagada_em) return txt("Lista não encontrada ou já apagada.", 404);
        const p = await passeioDe(L); if (!p) return txt("Passeio não encontrado.", 404);
        const ps: any[] = L.passageiros || [];
        const linhas = [
          "LISTA DE PASSAGEIROS", "",
          `Embarcação: ${p.lancha}`, `Data: ${dataBR(p.data)}`, `Horário de saída: ${p.saida}`, `Embarque: ${embCurto(p.embarque) || "-"}`,
          `Responsável pela reserva: ${[respNome(p.cliente), telLeg(p.telefone)].filter(Boolean).join(", ") || "-"}`, `Total a bordo com o comandante: ${ps.length + 1}`, "",
          `1. Comandante: ${p.comandante || "________________"}${p.comandanteDoc ? ` · CPF ${p.comandanteDoc}` : ""}`,
          ...ps.map((x, i) => `${i + 2}. ${x.nome}${x.doc ? ` · ${/^\d{3}\.\d{3}\.\d{3}-\d{2}$/.test(x.doc) ? "CPF " : ""}${x.doc}` : " · (sem documento)"}`),
        ];
        return txt(linhas.join("\n") + "\n");
      }
      if (!t || !/^[a-f0-9]{32}$/.test(t)) return json({ erro: "link" }, 404);
      const { data: L } = await db.from("listas_passageiros").select("*").eq("token", t).maybeSingle();
      if (!L) return json({ erro: "link" }, 404);
      const p = await passeioDe(L); if (!p) return json({ erro: "passeio" }, 404);
      const { hoje } = agoraBR();
      return json({ lancha: p.lancha, data: p.data, saida: p.saida, embarque: embCurto(p.embarque), pessoas: p.pessoas, lang: p.lang,
        responsavel: respNome(p.cliente), responsavel_tel: telLeg(p.telefone), brasileiro: waNum(p.telefone).startsWith("55"), // Rodrigo 31/12: brasileiro só vê CPF
        passageiros: L.apagada_em ? [] : L.passageiros || [], preenchida: !!L.preenchida_em,
        fechada: !!L.apagada_em || p.data < hoje });
    }
    if (req.method !== "POST") return json({ erro: "método" }, 405);
    const corpo = await req.json().catch(() => ({}));

    if (corpo.acao === "rodada") {
      const ch = req.headers.get("x-chave") || "";
      const k = ch ? (await db.from("resgate_config").select("chave").eq("id", 1).maybeSingle()).data : null;
      if (!(k?.chave && ch === k.chave)) return json({ erro: "chave" }, 403);
      return json(await rodada());
    }

    if (corpo.acao === "link") {
      const token = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
      const uid = (await db.auth.getUser(token)).data?.user?.id;
      if (!uid || !(await db.from("admins").select("user_id").eq("user_id", uid).maybeSingle()).data) return json({ erro: "sem acesso" }, 403);
      const bid = Number(corpo.bloqueio); if (!(bid > 0)) return json({ erro: "bloqueio" }, 400);
      if (!(await db.from("bloqueios").select("id").eq("id", bid).maybeSingle()).data) return json({ erro: "passeio" }, 404);
      await db.from("listas_passageiros").upsert({ bloqueio_id: bid }, { onConflict: "bloqueio_id", ignoreDuplicates: true });
      const { data: L } = await db.from("listas_passageiros").select("token, token_pdf, preenchida_em, pedida_em, pedida_status").eq("bloqueio_id", bid).single();
      return json({ preencher: `${SITE}/passageiros/?t=${L!.token}`, pdf: `${FN}?pdf=${L!.token_pdf}`, preenchida_em: L!.preenchida_em, pedida_em: L!.pedida_em, pedida_status: L!.pedida_status });
    }

    if (corpo.acao === "salvar") {
      const t = String(corpo.t || "");
      if (!/^[a-f0-9]{32}$/.test(t)) return json({ erro: "link" }, 404);
      const { data: L } = await db.from("listas_passageiros").select("*").eq("token", t).maybeSingle();
      if (!L) return json({ erro: "link" }, 404);
      const p = await passeioDe(L); if (!p) return json({ erro: "passeio" }, 404);
      if (L.apagada_em || p.data < agoraBR().hoje) return json({ erro: "fechada" }, 409);
      if (L.salvamentos >= 60) return json({ erro: "limite" }, 429);
      const brutos = Array.isArray(corpo.passageiros) ? corpo.passageiros : null;
      if (!brutos || brutos.length > 80) return json({ erro: "lista" }, 400);
      // Rodrigo 30/12: nome arrumado (maiúsculas), pelo menos nome e sobrenome, e nada repetido
      const ps: { nome: string; doc: string; i: number }[] = [], ruins: number[] = [], curtos: number[] = [];
      brutos.forEach((x: any, i: number) => {
        if ((x?.nome != null && typeof x.nome !== "string") || String(x?.nome ?? "").length > 200 || String(x?.doc ?? "").length > 60) { ruins.push(i); return; }
        const nome = nomeArruma(x?.nome);
        const doc = docArruma(x?.doc);
        if (!nome && !String(x?.doc ?? "").trim()) return; // linha vazia
        if (nome.length < 2 || nome.length > 90 || !/^[\p{L}\p{M} .'\-]+$/u.test(nome) || doc === null) { ruins.push(i); return; }
        if (nome.split(" ").filter(w => w.replace(/[.'\-]/g, "").length >= 2).length < 2) { curtos.push(i); return; }
        ps.push({ nome, doc: doc || "", i });
      });
      if (ruins.length) return json({ erro: "dados", linhas: ruins }, 400);
      if (curtos.length) return json({ erro: "sobrenome", linhas: curtos }, 400);
      const repetidos: number[] = [];
      const visto = new Map<string, number>();
      // homônimos com documentos diferentes podem (mãe e filha); sem documento, o nome não pode repetir
      for (const p of ps) for (const k of (p.doc && !/^crian/i.test(p.doc) ? [`d:${p.doc.replace(/[^A-Z0-9]/gi, "").toUpperCase()}`] : [`n:${semAcento(p.nome)}`])) {
        if (visto.has(k)) repetidos.push(visto.get(k)!, p.i); else visto.set(k, p.i);
      }
      if (repetidos.length) return json({ erro: "repetido", linhas: [...new Set(repetidos)] }, 400);
      if (!ps.length) return json({ erro: "vazia" }, 400);
      const agora = new Date().toISOString(), primeira = !L.preenchida_em;
      const { data: up, error } = await db.from("listas_passageiros").update({ passageiros: ps.map(({ nome, doc }) => ({ nome, doc })), preenchida_em: L.preenchida_em || agora, atualizada_em: agora, salvamentos: L.salvamentos + 1 })
        .eq("id", L.id).eq("salvamentos", L.salvamentos).select("*").maybeSingle();
      if (error || !up) return json({ erro: "tente de novo" }, 409);
      // o Rodrigo recebe o PDF na hora; correções em seguida (menos de 10 min) esperam 3 min parado e saem pela rodada
      if (primeira || !up.pdf_enviado_em || Date.parse(up.pdf_enviado_em) < Date.now() - 10 * 60e3) await avisarLista(up, p, !primeira);
      else await db.from("listas_passageiros").update({ pdf_pendente: true }).eq("id", up.id);
      return json({ ok: true, total: ps.length + 1 });
    }
    return json({ erro: "acao" }, 400);
  } catch (e) {
    console.error("passageiros", e);
    return json({ erro: "falha" }, 500);
  }
});
