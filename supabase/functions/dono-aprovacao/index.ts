// Búzios Lanchas: o dono aprova (ou recusa) a pré-reserva pelo WhatsApp (Rodrigo 2026-11-17).
// Antes só o administrador aprovava os pedidos das embarcações sem "Reserva automática", ligando para o dono para saber se estava livre.
// Agora, quando a equipe lança um pedido numa dessas embarcações, o dono recebe pelo número oficial (360dialog) o modelo de Utilidade
// dono_aprovar_reserva com um botão que abre /aprovar/?t=<token>, uma página sem login:
//  - "Está livre, aprovar": mesma aprovação do administrador (rpc dono_aprovar -> _aprovar_consulta); o cliente segue para o pagamento
//    pelo caminho de sempre (o Lucas recebe o aviso para mandar o link; se ninguém mandar, o número oficial manda depois).
//  - "Não está disponível" (link pequeno + confirmação na página): a consulta vai para Recusadas e o cliente recebe na hora, no mesmo
//    WhatsApp em que o Lucas atende, uma explicação gentil com até 2 embarcações livres no mesmo horário (ou que está tudo reservado).
//    Fora da janela de 24 h do cliente, sai o modelo reserva_indisponivel (Utilidade) e a resposta do cliente volta para o Lucas.
//  - Se o administrador já tiver aprovado ou recusado, a página só mostra isso.
// Modos:
//  POST {} com x-chave (pg_cron a cada minuto): manda o aviso aos donos das pré-reservas novas a qualquer hora (Rodrigo 06/12).
//  POST {acao:"ver"|"aprovar"|"recusar", t}: a página /aprovar/ (o token é a única credencial; validado no servidor).
//  POST {teste:"modelos"} com x-chave: situação dos modelos (só leitura).
// resgate_config.dono_aprov_ativo liga/desliga o envio aos donos. Sem nomes de pessoas da empresa e sem emoji nos textos.
import webpush from "npm:web-push@3.6.7";
import { createClient } from "npm:@supabase/supabase-js@2.45.4";

const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
const CORS = { "access-control-allow-origin": "*", "access-control-allow-headers": "authorization, apikey, content-type, x-client-info", "access-control-allow-methods": "POST, OPTIONS" };
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...CORS, "content-type": "application/json" } });
const SITE = "https://www.lanchaembuzios.com.br";
const D360 = "https://waba-v2.360dialog.io";
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const ES_DDI = ["34", "51", "52", "53", "54", "56", "57", "58", "502", "503", "504", "505", "506", "507", "591", "593", "595", "598"];
const PT_DDI = ["351", "244", "258", "238", "245", "239", "670"]; /* países de língua portuguesa: mensagem em português (caso Afonso +351, 2026-12-01) */

const dig = (s: unknown) => String(s ?? "").replace(/\D/g, "");
// telefone para o WhatsApp: BR sem DDI ganha 55; 55 repetido sai; estrangeiro fica como está
function waNum(s: unknown) {
  let d = dig(s);
  if (/^5555\d{10,11}$/.test(d)) d = d.slice(2);
  if ((d.length === 10 || d.length === 11) && !d.startsWith("55")) d = "55" + d;
  return d.length >= 10 && d.length <= 15 ? d : "";
}
const brl = (v: unknown) => "R$ " + Number(v).toLocaleString("pt-BR", { maximumFractionDigits: 0 });
const SLOT: Record<string, Record<string, string>> = {
  pt: { manha: "manhã", tarde: "tarde", dia: "dia inteiro", noite: "noite" },
  en: { manha: "morning", tarde: "afternoon", dia: "full day", noite: "night" },
  es: { manha: "mañana", tarde: "tarde", dia: "día completo", noite: "noche" },
};
const MES: Record<string, string[]> = {
  pt: ["janeiro", "fevereiro", "março", "abril", "maio", "junho", "julho", "agosto", "setembro", "outubro", "novembro", "dezembro"],
  en: ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"],
  es: ["enero", "febrero", "marzo", "abril", "mayo", "junio", "julio", "agosto", "septiembre", "octubre", "noviembre", "diciembre"],
};
// Sempre com o ano (Rodrigo 14/12): "21 de março de 2027" / "March 21, 2027" / "21 de marzo de 2027".
const dataLonga = (d: string, l: string) => { const [a, m, dd] = d.split("-").map(Number); const lg = MES[l] ? l : "pt"; return lg === "en" ? `${MES.en[m - 1]} ${dd}, ${a}` : `${dd} de ${MES[lg][m - 1]} de ${a}`; };
// horário exato (o Lucas pode lançar fora do padrão); sem hora lançada, o padrão do app para o turno
const STD: Record<string, string[]> = { manha: ["10:00", "14:00"], tarde: ["14:00", "18:00"], dia: ["10:00", "17:00"] };
const hora = (c: any, l: string) => {
  const [a, b] = c.hora_ini && c.hora_fim ? [String(c.hora_ini).slice(0, 5), String(c.hora_fim).slice(0, 5)] : (STD[c.horario] || []);
  return a ? (l === "en" ? `${a} to ${b}` : l === "es" ? `${a} a ${b}` : `${a} às ${b}`) : (SLOT[l][c.horario] || c.horario);
};
const primeiro = (n: unknown) => { const p = String(n || "").trim().split(/\s+/)[0] || ""; return p ? p[0].toUpperCase() + p.slice(1).toLowerCase() : ""; };
const langCli = (c: any, to: string) => ["pt", "en", "es"].includes(c.lang) && !(c.lang === "pt" && !to.startsWith("55") && !PT_DDI.some(d => to.startsWith(d))) ? c.lang : (to.startsWith("55") || PT_DDI.some(d => to.startsWith(d))) ? "pt" : ES_DDI.some(d => to.startsWith(d)) ? "es" : "en";

// ---------- modelos (criados sozinhos, no máximo 1 tentativa a cada 24 h; sem aprovação da Meta não envia) ----------
const MOD_DONO = "dono_aprovar_reserva";
const MOD_DONO_TXT = "Nova pré-reserva para a {{1}}: {{2}}, {{3}}, {{4}} pessoas. Valor para você: {{5}}.\n\nA embarcação está livre nesse horário? Toque no botão abaixo para aprovar. Se não estiver, você também pode avisar por lá.";
const MOD_DONO_EX = ["Midas", "20 de novembro", "14:00 às 18:00", "8", "R$ 2.000"];
// a pré-reserva já foi resolvida pela Búzios Lanchas antes do dono responder: ele fica sabendo e não precisa fazer nada
const MOD_FIM = "dono_reserva_resolvida";
const MOD_FIM_TXT = "A pré-reserva da {{1}} para {{2}}, {{3}}, já foi {{4}} pela Búzios Lanchas. Não precisa fazer mais nada nesse pedido.";
const MOD_FIM_EX = ["Midas", "20 de novembro", "14:00 às 18:00", "aprovada"];
const FIM_PALAVRA: Record<string, string> = { aprovada: "aprovada", recusada: "cancelada", resolvida: "resolvida" };
const MOD_INDISP = "reserva_indisponivel";
const MOD_INDISP_TXT: Record<string, string> = {
  pt_BR: "Olá, {{1}}. Infelizmente a embarcação {{2}} acabou sendo reservada por outro cliente para {{3}} e não está mais disponível nesse horário. Responda esta mensagem que mostramos as outras opções livres para essa data.",
  en: "Hello {{1}}. Unfortunately the {{2}} was just booked by another client for {{3}} and is no longer available at that time. Reply to this message and we will show you the other options available on that date.",
  es: "Hola, {{1}}. Lamentablemente la embarcación {{2}} fue reservada por otro cliente para el {{3}} y ya no está disponible en ese horario. Responde este mensaje y te mostramos las otras opciones libres para esa fecha.",
};
const MOD_INDISP_EX: Record<string, string[]> = { pt_BR: ["Ana", "Midas", "20 de novembro"], en: ["Ana", "Midas", "November 20"], es: ["Ana", "Midas", "20 de noviembre"] };
const LC: Record<string, string> = { pt: "pt_BR", en: "en", es: "es" };
// cliente de vendedor recebe as opções direto (true) ou só o vendedor recebe (false) (Rodrigo 02/01/2027)
const VEND_CLIENTE_AUTO = true;

async function d360Key() {
  const env = Deno.env.get("D360_API_KEY") || "";
  if (env) return env;
  const { data } = await db.from("segredos_app").select("valor").eq("nome", "D360_API_KEY").maybeSingle();
  return String(data?.valor || "");
}
async function modelos(key: string) {
  const r = await fetch(`${D360}/v1/configs/templates?limit=1000`, { headers: { "D360-API-KEY": key } });
  if (!r.ok) { console.error("modelos", r.status); return null; }
  const j = await r.json().catch(() => ({}));
  return (j.waba_templates || j.data || []) as any[];
}
const aprovado = (ts: any[] | null, nome: string, lc: string) =>
  !!ts?.some(t => t?.name === nome && String(t.language) === lc && String(t.status).toLowerCase() === "approved" && String(t.category).toUpperCase() === "UTILITY");
const velho = (x: unknown) => !x || Date.parse(String(x)) < Date.now() - 864e5;
// cria o que falta; cada modelo é conferido no máximo 1 vez a cada 24 h (marca em resgate_config)
async function criarModelos(key: string, ts: any[] | null, cfg: any) {
  if (!ts) return;
  const tem = (n: string, lc: string) => ts.some(t => t?.name === n && String(t.language) === lc);
  const agora = new Date().toISOString();
  if (velho(cfg.dono_modelo_em)) {
    cfg.dono_modelo_em = agora;
    await db.from("resgate_config").update({ dono_modelo_em: agora }).eq("id", 1);
    if (!tem(MOD_DONO, "pt_BR")) {
      const c = await fetch(`${D360}/v1/configs/templates`, {
        method: "POST", headers: { "D360-API-KEY": key, "content-type": "application/json" },
        body: JSON.stringify({ name: MOD_DONO, category: "UTILITY", language: "pt_BR", components: [
          { type: "BODY", text: MOD_DONO_TXT, example: { body_text: [MOD_DONO_EX] } },
          { type: "BUTTONS", buttons: [{ type: "URL", text: "Ver e aprovar", url: `${SITE}/aprovar/?t={{1}}`, example: [`${SITE}/aprovar/?t=3f2b6c1e-8d4a-4b7e-9c2d-1a5e7f9b0c3d`] }] },
        ] }),
      });
      console.log("modelo dono criado", c.status, c.ok ? "" : (await c.text()).slice(0, 300));
    }
  }
  if (velho(cfg.fim_modelo_em)) {
    cfg.fim_modelo_em = agora;
    await db.from("resgate_config").update({ fim_modelo_em: agora }).eq("id", 1);
    if (!tem(MOD_FIM, "pt_BR")) {
      const c = await fetch(`${D360}/v1/configs/templates`, {
        method: "POST", headers: { "D360-API-KEY": key, "content-type": "application/json" },
        body: JSON.stringify({ name: MOD_FIM, category: "UTILITY", language: "pt_BR", components: [{ type: "BODY", text: MOD_FIM_TXT, example: { body_text: [MOD_FIM_EX] } }] }),
      });
      console.log("modelo resolvida criado", c.status, c.ok ? "" : (await c.text()).slice(0, 300));
    }
  }
  if (velho(cfg.indisp_modelo_em)) {
    cfg.indisp_modelo_em = agora;
    await db.from("resgate_config").update({ indisp_modelo_em: agora }).eq("id", 1);
    for (const lc of Object.keys(MOD_INDISP_TXT).filter(lc => !tem(MOD_INDISP, lc))) {
      const c = await fetch(`${D360}/v1/configs/templates`, {
        method: "POST", headers: { "D360-API-KEY": key, "content-type": "application/json" },
        body: JSON.stringify({ name: MOD_INDISP, category: "UTILITY", language: lc, components: [{ type: "BODY", text: MOD_INDISP_TXT[lc], example: { body_text: [MOD_INDISP_EX[lc]] } }] }),
      });
      console.log("modelo indisponivel criado", lc, c.status, c.ok ? "" : (await c.text()).slice(0, 300));
    }
  }
}
async function enviar(key: string, corpo: unknown) {
  return (await enviarId(key, corpo)).ok;
}
// igual a enviar(), mas devolve também o id da mensagem (para a ponte mostrar ao Lucas o que o cliente recebeu; caso Jones 2026-11-30)
async function enviarId(key: string, corpo: unknown): Promise<{ ok: boolean; id: string | null }> {
  const r = await fetch(`${D360}/messages`, { method: "POST", headers: { "D360-API-KEY": key, "content-type": "application/json" }, body: JSON.stringify(corpo) });
  if (!r.ok) { console.error("wa falhou", r.status, (await r.text()).slice(0, 300)); return { ok: false, id: null }; }
  const j = await r.json().catch(() => null);
  return { ok: true, id: j?.messages?.[0]?.id ? String(j.messages[0].id) : null };
}
// opções oferecidas ao cliente, no formato gravado em aprovacoes_dono.opcoes / demora_opcoes
// deno-lint-ignore no-explicit-any
const opcoesGravar = (ops: any[]) => (ops || []).map(o => ({ lancha: o.lancha ?? o.slug ?? null, nome: o.nome ?? null, cap: o.cap ?? null, preco: o.preco ?? null,
  ...(o.oferta ? { oferta: o.oferta, vcod: o.vcod ?? null, comissao: o.comissao ?? null, link: linkOferta("pt", o) } : {}) }));
// venda do vendedor recusada pelo dono (Rodrigo 02/01/2027): cada opção já é uma venda do mesmo vendedor, com a mesma % de comissão;
// o cliente reserva pelo link e o pedido chega com o vendedor e a comissão, igual ao link que o próprio vendedor manda
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
// código curto do link (o mesmo do app do vendedor: uuid em base 62, 22 letras; o site aceita os dois)
const B62 = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";
const u2s = (u: string) => { let n = BigInt("0x" + u.replace(/-/g, "")), s = ""; while (n > 0n) { s = B62[Number(n % 62n)] + s; n /= 62n; } return s.padStart(22, "0"); };
const linkOferta = (l: string, o: any) => UUID_RE.test(String(o?.oferta || "")) && /^[a-z0-9-]+$/.test(String(o?.slug || o?.lancha || ""))
  ? `${SITE}${l === "pt" ? "" : "/" + l}/lancha/${o.slug || o.lancha}/?o=${u2s(String(o.oferta))}${/^[A-Za-z0-9]+$/.test(String(o.vcod || "")) ? "&v=" + o.vcod : ""}` : "";
const opcoesVendedor = (ops: any[]) => (ops || []).filter(o => linkOferta("pt", o));

// ---------- celular da equipe (web push e app iOS) ----------
let vapid = false;
let apnsJwt: { t: string; em: number } | null = null;
async function apnsToken() {
  if (apnsJwt && Date.now() - apnsJwt.em < 50 * 60e3) return apnsJwt.t;
  const pem = (Deno.env.get("APNS_KEY_P8") || "").replace(/-----[A-Z ]+-----/g, "").replace(/\s+/g, "");
  const key = await crypto.subtle.importKey("pkcs8", Uint8Array.from(atob(pem), c => c.charCodeAt(0)), { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const b64u = (b: Uint8Array) => btoa(String.fromCharCode(...b)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  const enc = (o: unknown) => b64u(new TextEncoder().encode(JSON.stringify(o)));
  const head = `${enc({ alg: "ES256", kid: Deno.env.get("APNS_KEY_ID") })}.${enc({ iss: Deno.env.get("APNS_TEAM_ID"), iat: Math.floor(Date.now() / 1000) })}`;
  const sig = new Uint8Array(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(head)));
  apnsJwt = { t: `${head}.${b64u(sig)}`, em: Date.now() };
  return apnsJwt.t;
}
async function push(ids: string[], msg: (l: string) => { title: string; body: string }, url: string, tag: string) {
  if (!ids.length) return 0;
  if (!vapid) {
    const { data: k } = await db.from("push_config").select("publica, privada").eq("id", 1).maybeSingle();
    if (!k) return 0;
    webpush.setVapidDetails(SITE, k.publica, k.privada); vapid = true;
  }
  const { data: subs } = await db.from("push_subs").select("endpoint, p256dh, auth, lang").in("user_id", ids);
  let n = 0;
  await Promise.all((subs || []).map(async s => {
    const m = msg(["pt", "en", "es"].includes(s.lang) ? s.lang : "pt");
    try {
      if (s.endpoint.startsWith("apns:")) {
        const r = await fetch(`https://api.push.apple.com/3/device/${s.endpoint.slice(5)}`, {
          method: "POST",
          headers: { authorization: `bearer ${await apnsToken()}`, "apns-topic": "br.com.lanchaembuzios.app", "apns-push-type": "alert", "apns-priority": "10", "apns-collapse-id": tag.slice(0, 64) },
          body: JSON.stringify({ aps: { alert: m, sound: "default" }, url }),
        });
        if (!r.ok) throw Object.assign(new Error(await r.text()), { statusCode: r.status });
      } else {
        await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, JSON.stringify({ ...m, url, tag }), { TTL: 86400, urgency: "high" });
      }
      n++;
    } catch (e: any) {
      const apns = s.endpoint.startsWith("apns:");
      console.error("push falhou", e?.statusCode, apns ? "apns" : new URL(s.endpoint).host);
      if (e?.statusCode === 404 || e?.statusCode === 410 || (apns && /BadDeviceToken|Unregistered/.test(String(e?.message)))) await db.from("push_subs").delete().eq("endpoint", s.endpoint);
    }
  }));
  return n;
}
const admins = async () => ((await db.from("admins").select("user_id")).data || []).map(a => a.user_id);
const operadores = async () => ((await db.from("papeis_painel").select("user_id").eq("papel", "operador")).data || []).map(a => a.user_id);
const nomeLancha = async (slug: string) => (await db.from("lanchas").select("nome").eq("slug", slug).maybeSingle()).data?.nome || slug;

// ---------- aviso aos donos (cron) ----------
async function avisarDonos(cfg: any) {
  const agora = Date.now(), br = new Date(agora - 3 * 3600e3), hBR = br.getUTCHours(), hoje = br.toISOString().slice(0, 10);
  // Rodrigo 06/12 (Angela, pré-reserva da noite só chegou ao dono às 7h): aviso ao DONO sai a qualquer hora, dono quer ganhar
  // dinheiro. De madrugada só fica parado o que fala com o CLIENTE (link automático e "seguimos aguardando") e o lembrete do prazo.
  const noite = hBR < 7 || hBR >= 22;
  // modelos cadastrados antes do primeiro pedido, para a Meta já ter aprovado quando precisar (confere 1 vez a cada 24 h)
  if (velho(cfg.dono_modelo_em) || velho(cfg.indisp_modelo_em) || velho(cfg.fim_modelo_em)) {
    const k = await d360Key();
    if (k) await criarModelos(k, await modelos(k), cfg).catch(e => console.error("criar modelos", e));
  }
  const fim = await avisarResolvidas().catch(e => (console.error("resolvidas", e), -1));
  if (!noite) await linkReservaAuto().catch(e => console.error("link auto", e));
  const { data: todas } = await db.from("lanchas").select("slug, nome, reserva_auto, dados");
  const L = new Map((todas || []).map(l => [l.slug, l]));
  const CONF = new Set((todas || []).filter(confirmaDono).map(l => l.slug));
  // Prazo do dono vale para TODA lancha em que o dono aprova (sem reserva automática), em Búzios também (Rodrigo 22/11, viagem):
  // lembrete ao dono + aviso à equipe; sem resposta, o cliente recebe "seguimos aguardando" + até 2 opções livres. Nada espera o Rodrigo.
  const PRZ = new Set((todas || []).filter(l => !l.reserva_auto || confirmaDono(l)).map(l => l.slug));
  const prazos = PRZ.size && !noite ? await prazosDono(PRZ, L).catch(e => (console.error("prazos", e), -1)) : 0;
  const COLS = "id, lancha, data, horario, hora_ini, hora_fim, pessoas, telefone, neto_garantido, grupo, criado_em, criado_por, pesca_kits, pesca_neto"; // kits de pesca lançados pelo Lucas (02/01/2027)
  const { data: cs0, error } = await db.from("consultas").select(COLS)
    .not("criado_por", "is", null).is("recusada_em", null).is("virou_pedido_em", null).is("grupo", null)
    .gte("data", hoje).gte("criado_em", new Date(agora - 864e5).toISOString()).order("id").limit(30);
  if (error) throw error;
  // Bordazul (dono confirma): o pedido feito direto no site também vai para o dono, 3 minutos depois (o cliente termina a janelinha)
  const { data: cs1 } = CONF.size ? await db.from("consultas").select(COLS)
    .is("criado_por", null).in("lancha", [...CONF]).is("recusada_em", null).is("virou_pedido_em", null).is("grupo", null)
    .gte("data", hoje).gte("criado_em", new Date(agora - 864e5).toISOString()).lte("criado_em", new Date(agora - 3 * 60e3).toISOString())
    .order("id").limit(20) : { data: [] as any[] };
  // Pedido que o cliente fez sozinho no site, em lancha sem reserva automática (Rodrigo 2026-11-24, Heber/Gratidão): também vai
  // ao dono, 2 minutos depois (o cliente termina o pedido). Antes ficava parado esperando o administrador liberar o sinal.
  const NAUTO = (todas || []).filter(l => !l.reserva_auto).map(l => l.slug);
  const { data: ped } = NAUTO.length ? await db.from("pedidos").select("id, cliente, lancha, data, horario, hora_ini, hora_fim, pessoas, criado_em, pesca_kits, pesca_neto")
    .eq("status", "pendente").is("sinal_liberado_em", null).is("bloqueio_id", null).in("lancha", NAUTO)
    // pedido novo (até 24 h) ou que o cliente mudou de data/horário na página de pagamento nas últimas 24 h
    .gte("data", hoje).or(`criado_em.gte.${new Date(agora - 864e5).toISOString()},atualizado_em.gte.${new Date(agora - 864e5).toISOString()}`)
    .lte("criado_em", new Date(agora - 2 * 60e3).toISOString())
    .order("id").limit(20) : { data: [] as any[] };
  const { data: pcl } = ped?.length ? await db.from("clientes").select("user_id, whatsapp").in("user_id", [...new Set(ped.map(p => p.cliente))]) : { data: [] as any[] };
  const wcl = new Map((pcl || []).map(x => [x.user_id, x.whatsapp]));
  const cs = [...(cs0 || []), ...(cs1 || []),
    ...(ped || []).map(p => ({ ...p, id: null, pedido_id: p.id, telefone: wcl.get(p.cliente) || "", neto_garantido: null, grupo: null, criado_por: null }))];
  // Teste nunca chega ao dono (17/12/2026: o teste "Midas sozinha" mandou o pedido de aprovação ao dono real da Midas).
  // Teste = conta de teste ou telefone fictício +55 21 90000-00xx.
  const CONTA_TESTE = "a82d0149-8041-4a18-8928-b7c4267fb99e";
  const ehTeste = (c: any) => c.cliente === CONTA_TESTE || c.criado_por === CONTA_TESTE || /^(55)?219000000\d\d$/.test(String(c.telefone || "").replace(/\D/g, ""));
  for (let i = cs.length - 1; i >= 0; i--) if (ehTeste(cs[i])) cs.splice(i, 1);
  if (!cs.length) return { pendentes: 0, resolvidas: fim, prazos };
  const slugs = [...new Set(cs.map(c => c.lancha))];
  const { data: ds } = await db.from("donos").select("lancha, user_id").in("lancha", slugs);
  const donoIds = [...new Set((ds || []).map(d => d.user_id))];
  const { data: ps } = donoIds.length ? await db.from("perfis").select("user_id, telefone").in("user_id", donoIds) : { data: [] as any[] };
  const tel = new Map((ps || []).map(p => [p.user_id, waNum(p.telefone)]));
  const cids = cs.filter(c => c.id != null).map(c => c.id), pids = cs.filter(c => c.pedido_id != null).map(c => c.pedido_id);
  const { data: ja } = cids.length ? await db.from("aprovacoes_dono").select("consulta_id, dono").in("consulta_id", cids) : { data: [] as any[] };
  const { data: jp } = pids.length ? await db.from("aprovacoes_dono").select("pedido_id, dono, slot, resposta, enviado_em").in("pedido_id", pids) : { data: [] as any[] };
  // pedido do site com horário mudado (o Lucas ajusta no mesmo pedido, só se o novo horário estiver livre) antes de o dono
  // responder: o dono recebe de novo o pedido de aprovação, com o horário certo (Rodrigo 2026-11-24)
  const slotP = new Map(cs.filter(c => c.pedido_id != null).map(c => [c.pedido_id, slotDe(c)]));
  const mudou = (x: any) => x.resposta == null && x.enviado_em && x.slot && x.slot !== slotP.get(x.pedido_id);
  const feito = new Set([...(ja || []).map(x => `${x.consulta_id}:${x.dono}`), ...(jp || []).filter(x => !mudou(x)).map(x => `${refDe(x)}:${x.dono}`)]);
  const alvos: { c: any; dono: string; to: string }[] = [];
  for (const c of cs) {
    const l = L.get(c.lancha);
    if (!l || l.reserva_auto) continue; // reserva automática já vira pré-reserva sozinha
    for (const d of (ds || []).filter(d => d.lancha === c.lancha)) {
      const to = tel.get(d.user_id) || "";
      if (to && !feito.has(`${refDe({ consulta_id: c.id, pedido_id: c.pedido_id })}:${d.user_id}`)) alvos.push({ c, dono: d.user_id, to });
    }
  }
  if (!alvos.length) return { pendentes: cs.length, enviados: 0 };
  const key = await d360Key();
  const wa = !!key && aprovado(await modelos(key), MOD_DONO, "pt_BR");
  // aviso no celular (app) sai sempre que o dono tiver o app; o WhatsApp só depois que a Meta aprovar o modelo.
  // Sem nenhum dos dois, não registra: quando o modelo for aprovado, o WhatsApp ainda sai.
  const { data: subs } = await db.from("push_subs").select("user_id").in("user_id", [...new Set(alvos.map(a => a.dono))]);
  const temApp = new Set((subs || []).map(x => x.user_id));
  let n = 0, np = 0;
  for (const { c, dono, to } of alvos.slice(0, 10)) {
    if (!wa && !temApp.has(dono)) continue;
    // O atendimento lançou o mesmo pedido que o cliente já tinha feito no site (consulta Bordazul ou pedido do site).
    // O dono já recebeu o botão: o mesmo botão passa a aprovar o pedido novo, sem segundo aviso.
    const t8 = dig(c.telefone).slice(-8);
    if (c.criado_por && t8) {
      const { data: ant } = await db.from("aprovacoes_dono").select("id, consulta_id").eq("dono", dono).eq("lancha", c.lancha).eq("data", c.data)
        .eq("tel_fim", t8).is("resposta", null).gte("criado_em", new Date(agora - 864e5).toISOString()).order("id", { ascending: false }).limit(1);
      if (ant?.length && ant[0].consulta_id !== c.id && (CONF.has(c.lancha) || ant[0].consulta_id == null)) {
        await db.from("aprovacoes_dono").update({ consulta_id: c.id, horario: c.horario }).eq("id", ant[0].id).is("resposta", null);
        console.log("aviso dono reaproveitado", c.id);
        continue;
      }
    }
    // pedido do site: se a equipe já lançou o mesmo cliente nessa lancha/data (o dono já recebeu ou respondeu), não manda outro
    if (c.pedido_id && t8) {
      const { data: ant } = await db.from("aprovacoes_dono").select("id").eq("dono", dono).eq("lancha", c.lancha).eq("data", c.data)
        .eq("tel_fim", t8).or(`pedido_id.is.null,pedido_id.neq.${c.pedido_id}`).gte("criado_em", new Date(agora - 864e5).toISOString()).limit(1);
      if (ant?.length) continue;
    }
    // registra antes de mandar: trava de duplicidade se o cron rodar duas vezes
    // (horário mudado: a mesma linha ganha link novo e o horário certo; o link antigo deixa de valer)
    const { data: reg, error: re } = c.pedido_id && (jp || []).some(x => x.pedido_id === c.pedido_id && x.dono === dono)
      ? await db.from("aprovacoes_dono").update({ horario: c.horario, slot: slotDe(c), token: crypto.randomUUID(), enviado_em: null, envio: "horario-mudou",
          lembrete_em: null, sem_resposta_em: null, sem_resposta_envio: null }).eq("pedido_id", c.pedido_id).eq("dono", dono).is("resposta", null).not("enviado_em", "is", null)
          .select("id, token").single()
      : await db.from("aprovacoes_dono")
        .insert({ consulta_id: c.id ?? null, pedido_id: c.pedido_id ?? null, dono, lancha: c.lancha, data: c.data, horario: c.horario, tel_fim: t8 || null, slot: c.pedido_id ? slotDe(c) : null })
        .select("id, token").single();
    if (re || !reg) { if (!String(re?.message || "").includes("duplicate")) console.error("registro", re?.message); continue; }
    let neto = c.neto_garantido;
    if (neto == null) neto = (await db.rpc("preco_neto_tabela", { l: c.lancha, d: c.data, h: c.horario })).data;
    // kits de pesca (Rodrigo 2026-12-10): o líquido dos kits vai junto no que o dono recebe
    if (+neto > 0 && +(c as any).pesca_neto > 0) neto = +neto + +(c as any).pesca_neto;
    const kitTxt = +(c as any).pesca_kits > 0 ? ` (com ${+(c as any).pesca_kits} kit${+(c as any).pesca_kits > 1 ? "s" : ""} de pesca)` : "";
    const nomeL = L.get(c.lancha)!.nome, quando = `${dataLonga(c.data, "pt")}, ${hora(c, "pt")}`;
    // Rodrigo 2026-11-22: o dono sabe até quando a lancha fica segura para o cliente pagar (prazo conta da aprovação)
    const ate = (await db.rpc("_prazo_pre_fim", { criado: new Date().toISOString(), d: c.data }).then(r => r.data, () => null)) as string | null;
    const ateTxt = ate && !isNaN(Date.parse(ate)) ? new Date(ate).toLocaleString("pt-BR", { timeZone: "America/Sao_Paulo", day: "2-digit", month: "2-digit", hour: "2-digit", minute: "2-digit" }).replace(",", " às") : "";
    const p = temApp.has(dono) ? await push([dono], () => ({ title: `Nova pré-reserva: ${nomeL}`,
      body: `${quando}, ${c.pessoas || "-"} pessoas${+neto > 0 ? `. Você recebe ${brl(neto)}${kitTxt}` : ""}.${ateTxt ? ` Aprovando agora, fica segura para o cliente pagar até ${ateTxt}.` : ""} Toque para aprovar.` }),
      `/aprovar/?t=${reg.token}`, `dono_aprov-${refDe({ consulta_id: c.id, pedido_id: c.pedido_id })}`).catch(e => (console.error("push dono", e), 0)) : 0;
    if (p) np++;
    const ok = wa && await enviar(key, { messaging_product: "whatsapp", recipient_type: "individual", to, type: "template",
      template: { name: MOD_DONO, language: { code: "pt_BR" }, components: [
        { type: "body", parameters: [nomeL, dataLonga(c.data, "pt"), hora(c, "pt"), String(c.pessoas || "-"), +neto > 0 ? brl(neto) : "a combinar"].map(text => ({ type: "text", text })) },
        { type: "button", sub_type: "url", index: "0", parameters: [{ type: "text", text: reg.token }] },
      ] } });
    await db.from("aprovacoes_dono").update({ enviado_em: new Date().toISOString(), envio: [ok ? "whatsapp" : wa ? "whatsapp_falhou" : "", p ? "app" : ""].filter(Boolean).join("+") || "falhou" }).eq("id", reg.id);
    if (ok) { n++; console.log("aviso dono ok", c.id ?? `pedido ${c.pedido_id}`); }
  }
  return { pendentes: cs.length, enviados: n, app: np, prazos, modelo: wa ? "aprovado" : "esperando a Meta" };
}

// ---------- Bordazul: o dono confirma antes do pagamento (Rodrigo 2026-11-21) ----------
// Embarcação com dados.confirma_dono, ou de cidade diferente de Búzios: o dono não mantém a agenda, então todo pedido espera o ok dele.
// Mesma regra do banco (lancha_confirma_dono). Em Búzios nada muda.
// deno-lint-ignore no-explicit-any
function confirmaDono(l: any) {
  const d = l?.dados || {};
  if (Object.prototype.hasOwnProperty.call(d, "confirma_dono")) return d.confirma_dono === true || d.confirma_dono === "true";
  return String(d.cidade || "buzios") !== "buzios";
}
// Dono sem resposta: lembrete em 30 min (15 se o passeio é hoje), com aviso à equipe. Mais 30 min (15) sem resposta: o cliente
// recebe UMA mensagem gentil (seguimos aguardando + até 2 opções parecidas para consultar) e a equipe é avisada. O pedido continua
// valendo: se o dono aprovar depois, segue para o pagamento normalmente. Só roda das 7h às 22h; aviso enviado de madrugada conta o prazo a partir das 7h.
const PRAZO_MIN = (hoje: boolean) => hoje ? 15 : 30;
// deno-lint-ignore no-explicit-any
async function prazosDono(CONF: Set<string>, L: Map<string, any>) {
  const agora = Date.now(), hoje = new Date(agora - 3 * 3600e3).toISOString().slice(0, 10);
  const { data: rs, error } = await db.from("aprovacoes_dono").select("id, token, consulta_id, pedido_id, dono, lancha, data, horario, enviado_em, lembrete_em")
    .is("resposta", null).is("sem_resposta_em", null).not("enviado_em", "is", null).in("lancha", [...CONF])
    .gte("criado_em", new Date(agora - 3 * 864e5).toISOString()).order("id").limit(30);
  if (error) throw error;
  let n = 0, key = "";
  const feitos = new Set<string>();
  for (const a of rs || []) {
    const min = PRAZO_MIN(a.data === hoje) * 60e3;
    // aviso que saiu de madrugada: o prazo do dono só começa a contar às 7h (ele estava dormindo)
    const base = Math.max(a.lembrete_em ? Date.parse(a.lembrete_em) : Date.parse(a.enviado_em), Date.parse(`${hoje}T10:00:00Z`));
    if (agora - base < min) continue;
    const v = (await db.rpc("dono_aprovacao_ver", { tok: a.token })).data;
    if (v?.estado !== "pendente") continue;
    const nomeL = L.get(a.lancha)?.nome || a.lancha, quando = `${dataLonga(a.data, "pt")}, ${hora({ ...a, hora_ini: v.hora_ini, hora_fim: v.hora_fim }, "pt")}`;
    const cli = v.cliente ? ` · ${v.cliente}` : "";
    if (!a.lembrete_em) {
      // marca antes de mandar: não repete se o cron rodar duas vezes
      const { data: up } = await db.from("aprovacoes_dono").update({ lembrete_em: new Date().toISOString() }).eq("id", a.id).is("lembrete_em", null).select("id");
      if (!up?.length) continue;
      await push([a.dono], () => ({ title: `Pedido esperando você: ${nomeL}`, body: `${quando}, ${v.pessoas || "-"} pessoas. O cliente está aguardando a sua confirmação. Toque para responder.` }),
        `/aprovar/?t=${a.token}`, `dono_aprov-${refDe(a)}`).catch(() => 0);
      const { data: pf } = await db.from("perfis").select("telefone").eq("user_id", a.dono).maybeSingle();
      const to = waNum(pf?.telefone);
      if (!key) key = await d360Key();
      if (to && key && aprovado(await modelos(key), MOD_DONO, "pt_BR")) {
        await enviar(key, { messaging_product: "whatsapp", recipient_type: "individual", to, type: "template",
          template: { name: MOD_DONO, language: { code: "pt_BR" }, components: [
            { type: "body", parameters: [nomeL, dataLonga(a.data, "pt"), hora({ ...a, hora_ini: v.hora_ini, hora_fim: v.hora_fim }, "pt"), String(v.pessoas || "-"), +v.neto > 0 ? brl(v.neto) : "a combinar"].map(text => ({ type: "text", text })) },
            { type: "button", sub_type: "url", index: "0", parameters: [{ type: "text", text: a.token }] },
          ] } });
      }
      if (!feitos.has(refDe(a))) {
        await push(await admins(), () => ({ title: `Dono ainda não respondeu: ${nomeL}`, body: `${quando}${cli}. Mandamos um lembrete ao dono.` }),
          "/login/?pedidos=1", `op_pedido-${refDe(a)}`).catch(() => 0);
      }
      feitos.add(refDe(a)); n++;
      continue;
    }
    // segundo prazo: uma vez por pedido (marca todas as linhas do pedido, mesmo com mais de um dono)
    const col = a.consulta_id != null ? "consulta_id" : "pedido_id", val = a.consulta_id ?? a.pedido_id;
    const { data: up } = await db.from("aprovacoes_dono").update({ sem_resposta_em: new Date().toISOString() }).eq(col, val).is("sem_resposta_em", null).select("id");
    if (!up?.length || feitos.has(refDe(a))) continue;
    feitos.add(refDe(a));
    const c = await clienteDe(a);
    let envio = "sem_consulta";
    if (c) {
      const ops = (await db.rpc("alternativas_livres", { p_lancha: c.lancha, p_data: c.data, p_horario: c.horario, p_pessoas: c.pessoas, p_hi: c.hora_ini, p_hf: c.hora_fim, p_max: 2 })).data || [];
      envio = await avisarClienteDemora({ ...c, opcoes: ops }, nomeL, { col, val }).catch(e => (console.error("cliente demora", e), "falhou"));
    }
    await db.from("aprovacoes_dono").update({ sem_resposta_envio: envio }).eq(col, val);
    const avisado = envio === "texto";
    await push(await admins(), () => ({ title: `Dono sem resposta: ${nomeL}`,
      body: `${quando}${cli}. ` + (avisado ? "O cliente recebeu a mensagem de que seguimos aguardando, com outras opções." : c?.vendedor ? "Cliente de vendedor: o vendedor fala com ele." : "Não deu para avisar o cliente automaticamente: fale com ele.") }),
      "/login/?pedidos=1", `op_pedido-${refDe(a)}`).catch(() => 0);
    n++;
  }
  return n;
}
// Reserva automática (qualquer lancha com "Reserva automática", não só a Miss Bardot): o banco libera o sinal do pedido do site
// sozinho, mas o link não ia pelo WhatsApp (só aparecia no app do cliente). Agora vai o mesmo WhatsApp do "Liberar pagamento",
// igual quando o dono ou o administrador aprova (Rodrigo 2026-11-24). Pedidos liberados nas últimas 12 h, 1 minuto depois.
async function linkReservaAuto() {
  const agora = Date.now();
  const { data: auto } = await db.from("lanchas").select("slug").eq("reserva_auto", true);
  const slugs = (auto || []).map(l => l.slug);
  if (!slugs.length) return 0;
  const { data: ps0, error } = await db.from("pedidos").select("id, criado_em, bloqueio_id, sinal_valor, jetski_valor, fotografo_valor, pesca_valor, barman_valor, mercado_valor, bloqueios(criado_em)")
    .eq("status", "pendente").in("lancha", slugs).is("wa_central_em", null).is("comprovante_em", null).gt("sinal_valor", 0)
    // só o pedido que o cliente fez no site: o lançado pelo Lucas/vendedor já tem pré-reserva (bloqueio) e o link sai pelo caminho dele.
    // Pedido do site com vendedor (link/QR do vendedor) também entra desde 09/12: o banco libera sozinho quando o valor confere.
    // Desde 11/12 o pedido do site vira pré-reserva ao liberar (Rodrigo): entra também, se a pré-reserva nasceu depois do pedido
    // (a do Lucas nasce antes do pedido, que só aparece quando o cliente abre o convite)
    .gte("sinal_liberado_em", new Date(agora - 12 * 3600e3).toISOString()).lte("sinal_liberado_em", new Date(agora - 60e3).toISOString())
    .order("id").limit(20);
  if (error) throw error;
  // deno-lint-ignore no-explicit-any
  const ps1 = (ps0 || []).filter((p: any) => { const b = Array.isArray(p.bloqueios) ? p.bloqueios[0] : p.bloqueios;
    return !p.bloqueio_id || (b?.criado_em && Date.parse(b.criado_em) >= Date.parse(p.criado_em)); });
  // Pré-reserva que já teve convite enviado, ou que é de grupo (o link do grupo sai pelo caminho do grupo), nunca recebe este link
  // (18/12/2026: prazo de um grupo estendido mexeu na hora da pré-reserva e o cliente recebeu um link avulso em dólar às 7h).
  // deno-lint-ignore no-explicit-any
  const bids = ps1.filter((p: any) => p.bloqueio_id).map((p: any) => p.bloqueio_id);
  // deno-lint-ignore no-explicit-any
  const { data: an } = bids.length ? await db.from("anotacoes").select("bloqueio_id, grupo, wa_convite_em").in("bloqueio_id", bids) : { data: [] as any[] };
  // deno-lint-ignore no-explicit-any
  const pula = new Set((an || []).filter((a: any) => a.grupo != null || a.wa_convite_em != null).map((a: any) => a.bloqueio_id));
  // deno-lint-ignore no-explicit-any
  const ps = ps1.filter((p: any) => !pula.has(p.bloqueio_id)).slice(0, 5);
  const srk = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
  const call = (body: unknown) => fetch(`${Deno.env.get("SUPABASE_URL")}/functions/v1/paypal-checkout`, { method: "POST",
    headers: { authorization: `Bearer ${srk}`, apikey: srk, "content-type": "application/json" }, body: JSON.stringify(body) }).then(x => x.json()).catch(() => null);
  let n = 0;
  for (const p of ps || []) {
    const { data: c } = await db.from("pagamentos_pp").select("pedido").eq("pedido", p.id).maybeSingle();
    const r = c ? await call({ acao: "avisar_wa", pid: p.id })
      : await call({ acao: "link", pid: p.id, valor: +p.sinal_valor + (+p.jetski_valor || 0) + (+p.fotografo_valor || 0) + (+p.pesca_valor || 0) + (+p.barman_valor || 0) + (+p.mercado_valor || 0), moeda: "BRL" });
    console.log("link reserva automática", p.id, r?.wa ? "wa" : "sem_wa", JSON.stringify(r?.erro || ""));
    if (r?.wa) { n++; continue; }
    // não saiu (sem WhatsApp no cadastro, modelo recusado...): marca para não tentar de novo a cada minuto e avisa a equipe
    const { data: up } = await db.from("pedidos").update({ wa_central_em: new Date().toISOString() }).eq("id", p.id).is("wa_central_em", null).select("id");
    if (up?.length) await push(await admins(), () => ({ title: "Mande o link de pagamento", body: `Pedido ${p.id}: o sinal foi liberado sozinho, mas o WhatsApp automático com o link não saiu. Mande pelo app.` }),
      "/login/?pedidos=1", `op_link-p${p.id}`).catch(() => 0);
  }
  return n;
}
// horário do pedido do site (turno + horas exatas), para saber se mudou depois do aviso ao dono
// deno-lint-ignore no-explicit-any
const slotDe = (c: any) => `${c.horario}|${String(c.hora_ini || "").slice(0, 5)}|${String(c.hora_fim || "").slice(0, 5)}`;
// etiqueta/chave de uma linha de aprovacoes_dono: a consulta (Lucas/vendedor) ou o pedido feito no site ("p" + id)
// deno-lint-ignore no-explicit-any
const refDe = (a: any) => a.consulta_id != null ? String(a.consulta_id) : `p${a.pedido_id}`;
// dados do cliente para a mensagem de demora: da consulta, ou do pedido do site (telefone e nome da conta do cliente)
// deno-lint-ignore no-explicit-any
async function clienteDe(a: any): Promise<any> {
  if (a.consulta_id != null) return (await db.from("consultas").select("id, lancha, data, horario, hora_ini, hora_fim, pessoas, nome, telefone, lang, vendedor").eq("id", a.consulta_id).maybeSingle()).data;
  const { data: p } = await db.from("pedidos").select("id, cliente, lancha, data, horario, hora_ini, hora_fim, pessoas, vendedor").eq("id", a.pedido_id).maybeSingle();
  if (!p) return null;
  const { data: cl } = await db.from("clientes").select("nome, whatsapp").eq("user_id", p.cliente).maybeSingle();
  return { ...p, nome: cl?.nome || "", telefone: cl?.whatsapp || "", lang: null };
}
// deno-lint-ignore no-explicit-any
function textoDemora(l: string, r: any, nomeL: string) {
  const nome = primeiro(r.nome), quando = `${dataLonga(r.data, l)} (${hora(r, l)})`, ops: any[] = r.opcoes || [];
  const lista = ops.map(o => l === "en" ? `- ${o.nome}, up to ${o.cap} people, ${brl(o.preco)}` : l === "es" ? `- ${o.nome}, hasta ${o.cap} personas, ${brl(o.preco)}` : `- ${o.nome}, até ${o.cap} pessoas, ${brl(o.preco)}`).join("\n");
  if (l === "en") return `Hello${nome ? " " + nome : ""}. The person in charge of the ${nomeL} has not confirmed ${quando} yet. We are still waiting and will let you know as soon as they reply.` +
    (ops.length ? `\n\nIf you prefer, we can also check these similar options for the same time:\n${lista}\n\nJust reply here.` : "");
  if (l === "es") return `Hola${nome ? ", " + nome : ""}. El responsable de la ${nomeL} todavía no confirmó el ${quando}. Seguimos esperando y te avisamos apenas responda.` +
    (ops.length ? `\n\nSi prefieres, también podemos consultar estas opciones parecidas para el mismo horario:\n${lista}\n\nSolo responde aquí.` : "");
  return `Olá${nome ? ", " + nome : ""}. O responsável pela ${nomeL} ainda não confirmou ${quando}. Seguimos aguardando e te avisamos assim que ele responder.` +
    (ops.length ? `\n\nSe preferir, também podemos consultar estas opções parecidas para o mesmo horário:\n${lista}\n\nÉ só responder aqui.` : "");
}
// só texto livre: o cliente acabou de falar com a gente (janela de 24 h). Fora dela não manda nada (a equipe é avisada).
// deno-lint-ignore no-explicit-any
async function avisarClienteDemora(r: any, nomeL: string, onde?: { col: string; val: unknown }) {
  if (r.vendedor) return "vendedor";
  const to = waNum(r.telefone);
  if (!to) return "sem_telefone";
  const key = await d360Key();
  if (!key) return "sem_chave";
  const l = langCli(r, to);
  const texto = textoDemora(l, r, nomeL);
  const e = await enviarId(key, { messaging_product: "whatsapp", recipient_type: "individual", to, type: "text", text: { body: texto, preview_url: false } });
  // grava o texto e as opções para a ponte/vigia mostrarem ao Lucas (essa mensagem não passa pela VPS)
  if (e.ok && onde) await db.from("aprovacoes_dono").update({ demora_texto: texto, demora_opcoes: opcoesGravar(r.opcoes), demora_wa_msg_id: e.id }).eq(onde.col, onde.val)
    .then(({ error }) => error && console.error("gravar demora", error.message));
  return e.ok ? "texto" : "fora_24h";
}

// ---------- dono avisado quando a Búzios Lanchas resolveu antes dele (Rodrigo 2026-11-18) ----------
// Aviso que já saiu, dono ainda não respondeu e a consulta foi aprovada, recusada ou fechada pela equipe: avisa uma vez
// (celular se tiver o app; WhatsApp pelo modelo dono_reserva_resolvida, ou texto livre enquanto a Meta não aprova o modelo).
async function avisarResolvidas() {
  const { data: rs, error } = await db.from("aprovacoes_dono").select("id, token, dono, lancha, data, horario, consulta_id, pedido_id")
    .is("resposta", null).is("fim_avisado_em", null).not("enviado_em", "is", null)
    .gte("criado_em", new Date(Date.now() - 3 * 864e5).toISOString()).order("id").limit(20);
  if (error) throw error;
  if (!rs?.length) return 0;
  let key = "", ts: any[] | null = null, n = 0;
  for (const a of rs) {
    const v = (await db.rpc("dono_aprovacao_ver", { tok: a.token })).data;
    const est = v?.estado;
    if (est === "pendente") continue;
    // marca antes de mandar: não repete se o cron rodar duas vezes
    const { data: up } = await db.from("aprovacoes_dono").update({ fim_avisado_em: new Date().toISOString(), fim_estado: est })
      .eq("id", a.id).is("fim_avisado_em", null).select("id");
    if (!up?.length || !FIM_PALAVRA[est]) continue; // vencida ou link inválido: nada a avisar
    const nomeL = v.lancha || await nomeLancha(a.lancha), quando = hora({ ...a, hora_ini: v.hora_ini, hora_fim: v.hora_fim }, "pt"), dia = dataLonga(a.data, "pt");
    const pal = FIM_PALAVRA[est];
    const p = await push([a.dono], () => ({ title: `Pré-reserva já ${pal}: ${nomeL}`,
      body: `${dia}, ${quando}. A Búzios Lanchas já resolveu esse pedido. Não precisa fazer mais nada.` }),
      `/aprovar/?t=${a.token}`, `dono_aprov-${refDe(a)}`).catch(() => 0);
    const { data: pf } = await db.from("perfis").select("telefone").eq("user_id", a.dono).maybeSingle();
    const to = waNum(pf?.telefone);
    let w = "";
    if (to) {
      if (!key) { key = await d360Key(); ts = key ? await modelos(key) : null; }
      if (key) {
        const txt = `A pré-reserva da ${nomeL} para ${dia}, ${quando}, já foi ${pal} pela Búzios Lanchas. Não precisa fazer mais nada nesse pedido.`;
        // o modelo chega sempre; o texto livre só chega se o dono falou com o número nas últimas 24 h (por isso fica de reserva)
        if (aprovado(ts, MOD_FIM, "pt_BR")) w = await enviar(key, { messaging_product: "whatsapp", recipient_type: "individual", to, type: "template",
          template: { name: MOD_FIM, language: { code: "pt_BR" }, components: [{ type: "body", parameters: [nomeL, dia, quando, pal].map(text => ({ type: "text", text })) }] } }) ? "modelo" : "modelo_falhou";
        else w = await enviar(key, { messaging_product: "whatsapp", recipient_type: "individual", to, type: "text", text: { body: txt, preview_url: false } }) ? "texto" : "texto_falhou";
      }
    }
    await db.from("aprovacoes_dono").update({ fim_estado: `${est}:${[w, p ? "app" : ""].filter(Boolean).join("+") || "nada"}` }).eq("id", a.id);
    n++;
  }
  return n;
}

// ---------- cliente avisado quando o dono recusa ----------
// cliente de vendedor: cada opção vai com o link da venda do vendedor (mesma comissão) e o cliente reserva sozinho por ele
function textoClienteVendedor(l: string, r: any, nomeL: string) {
  const nome = primeiro(r.nome), quando = `${dataLonga(r.data, l)} (${hora(r, l)})`, ops: any[] = opcoesVendedor(r.opcoes);
  const neutro = r.motivo === "manutencao" || r.motivo === "outro";
  const lista = ops.map(o => (l === "en" ? `- ${o.nome}, up to ${o.cap} people, ${brl(o.preco)}` : l === "es" ? `- ${o.nome}, hasta ${o.cap} personas, ${brl(o.preco)}` : `- ${o.nome}, até ${o.cap} pessoas, ${brl(o.preco)}`) + `\n${linkOferta(l, o)}`).join("\n\n");
  if (l === "en") return `Hello${nome ? " " + nome : ""}. Unfortunately, ${neutro ? `the owner of the ${nomeL} let us know it will not be available on ${quando}.` : `the owner of the ${nomeL} closed ${quando} with another client, and it is no longer available at that time.`} We are sorry for the inconvenience.\n\n` +
    `These options are available at the same time:\n\n${lista}\n\nTo book, just open the link of the one you prefer and tap *Book online*.`;
  if (l === "es") return `Hola${nome ? ", " + nome : ""}. Lamentablemente, ${neutro ? `el dueño de la ${nomeL} nos avisó que no estará disponible el ${quando}.` : `el dueño de la ${nomeL} cerró el ${quando} con otro cliente, y ya no está disponible en ese horario.`} Disculpa las molestias.\n\n` +
    `Tenemos estas opciones libres en el mismo horario:\n\n${lista}\n\nPara reservar, solo abre el enlace de la que prefieras y toca *Reservar online*.`;
  return `Olá${nome ? ", " + nome : ""}. Infelizmente, ${neutro ? `o dono da ${nomeL} nos avisou que ela não vai estar disponível no dia ${quando}.` : `o dono da ${nomeL} acabou fechando ${quando} com outro cliente, e ela não está mais disponível nesse horário.`} Pedimos desculpas pelo transtorno.\n\n` +
    `Temos estas opções livres no mesmo horário:\n\n${lista}\n\nPara reservar, é só abrir o link da que preferir e tocar em *Reservar online*.`;
}
function textoCliente(l: string, r: any, nomeL: string) {
  const nome = primeiro(r.nome), quando = `${dataLonga(r.data, l)} (${hora(r, l)})`, ops: any[] = r.opcoes || [];
  // manutenção ou outro motivo (Rodrigo 2026-12-01): não diz ao cliente que o dono fechou com outro cliente
  const neutro = r.motivo === "manutencao" || r.motivo === "outro";
  const lista = ops.map(o => l === "en" ? `- ${o.nome}, up to ${o.cap} people, ${brl(o.preco)}` : l === "es" ? `- ${o.nome}, hasta ${o.cap} personas, ${brl(o.preco)}` : `- ${o.nome}, até ${o.cap} pessoas, ${brl(o.preco)}`).join("\n");
  if (l === "en") return `Hello${nome ? " " + nome : ""}. Unfortunately, while we were finishing your booking, ${neutro ? `the owner of the ${nomeL} let us know it will not be available on ${quando}.` : `the owner of the ${nomeL} closed ${quando} with another client, and it is no longer available at that time.`} We are sorry for the inconvenience.\n\n` +
    (ops.length ? `These options are available at the same time:\n${lista}\n\nIf you would like one of them, just reply here and we will continue with your booking.` : `Unfortunately all our options for that time are already booked. If you like, we can look at another date or time, just reply here.`);
  if (l === "es") return `Hola${nome ? ", " + nome : ""}. Lamentablemente, mientras terminábamos tu reserva, ${neutro ? `el dueño de la ${nomeL} nos avisó que no estará disponible el ${quando}.` : `el dueño de la ${nomeL} cerró el ${quando} con otro cliente, y ya no está disponible en ese horario.`} Disculpa las molestias.\n\n` +
    (ops.length ? `Tenemos estas opciones libres en el mismo horario:\n${lista}\n\nSi quieres una de ellas, solo responde aquí y seguimos con la reserva.` : `Lamentablemente todas nuestras opciones para ese horario ya están reservadas. Si quieres, podemos ver otra fecha u horario, solo responde aquí.`);
  return `Olá${nome ? ", " + nome : ""}. Infelizmente, enquanto finalizávamos a sua reserva, ${neutro ? `o dono da ${nomeL} nos avisou que ela não vai estar disponível no dia ${quando}.` : `o dono da ${nomeL} acabou fechando ${quando} com outro cliente, e ela não está mais disponível nesse horário.`} Pedimos desculpas pelo transtorno.\n\n` +
    (ops.length ? `Temos estas opções livres no mesmo horário:\n${lista}\n\nSe quiser uma delas, é só responder aqui que seguimos com a reserva.` : `Infelizmente todas as nossas opções para esse horário já estão reservadas. Se quiser, podemos ver outra data ou horário, é só responder aqui.`);
}
// grava em aprovacoes_dono (token t) o texto que o cliente recebeu, as opções oferecidas e o id da mensagem: essa mensagem sai
// direto pela 360dialog e não passa pela VPS, então sem isso o Lucas e o lembrete do vigia não sabem da recusa (caso Jones 2026-11-30)
// deno-lint-ignore no-explicit-any
async function gravarEnvioRecusa(t: string, texto: string | null, ops: any[], id: string | null) {
  const { error } = await db.from("aprovacoes_dono").update({ envio_texto: texto, opcoes: opcoesGravar(ops), wa_msg_id: id }).eq("token", t);
  if (error) console.error("gravar recusa", error.message);
}
async function avisarCliente(r: any, nomeL: string, t: string) {
  // cliente de vendedor (Rodrigo 02/01/2027): com opções livres, ele recebe na hora as lanchas com o link da venda do vendedor
  // (mesma comissão). Só texto livre, dentro das 24 h: o modelo não leva link, e fora da janela quem manda é o vendedor, pelo
  // botão pronto na Área do vendedor (assim o cliente não cai numa conversa nova com o atendimento sem a venda do vendedor).
  if (r.vendedor) {
    const ops = opcoesVendedor(r.opcoes);
    if (!VEND_CLIENTE_AUTO || !ops.length) return "vendedor";
    const to = waNum(r.telefone);
    if (!to) return "vendedor_sem_telefone";
    const key = await d360Key();
    if (!key) return "vendedor_sem_chave";
    const l = langCli(r, to);
    const texto = textoClienteVendedor(l, r, nomeL);
    const e = await enviarId(key, { messaging_product: "whatsapp", recipient_type: "individual", to, type: "text", text: { body: texto, preview_url: false } });
    if (e.ok) { await gravarEnvioRecusa(t, texto, ops, e.id); return "texto"; }
    await gravarEnvioRecusa(t, null, ops, null); // o vendedor e o Lucas veem as opções e os links mesmo sem o envio
    return "vendedor_fora_24h";
  }
  const to = waNum(r.telefone);
  if (!to) return "sem_telefone";
  const key = await d360Key();
  if (!key) return "sem_chave";
  const l = langCli(r, to);
  // dentro das 24 h da última mensagem do cliente: texto livre; fora, a API recusa e vai o modelo
  const texto = textoCliente(l, r, nomeL);
  const e = await enviarId(key, { messaging_product: "whatsapp", recipient_type: "individual", to, type: "text", text: { body: texto, preview_url: false } });
  if (e.ok) { await gravarEnvioRecusa(t, texto, r.opcoes, e.id); return "texto"; }
  const ts = await modelos(key);
  if (!aprovado(ts, MOD_INDISP, LC[l])) return "fora_24h_sem_modelo";
  const pars = [primeiro(r.nome) || (l === "en" ? "there" : l === "es" ? "cliente" : "tudo bem"), nomeL, dataLonga(r.data, l)];
  const m = await enviarId(key, { messaging_product: "whatsapp", recipient_type: "individual", to, type: "template",
    template: { name: MOD_INDISP, language: { code: LC[l] }, components: [
      { type: "body", parameters: pars.map(text => ({ type: "text", text })) },
    ] } });
  // modelo não leva as opções: grava só o aviso (o Lucas vê que a lancha ficou indisponível)
  if (m.ok) await gravarEnvioRecusa(t, `[modelo ${MOD_INDISP}] ${nomeL} indisponível em ${dataLonga(r.data, l)}`, [], m.id);
  return m.ok ? "modelo" : "falhou";
}

// o que a recusa deixou bloqueado e ainda está lá (o dono pode ter desbloqueado no calendário depois)
async function bloqueioDaRecusa(t: string) {
  const a = (await db.from("aprovacoes_dono").select("motivo, bloqueio_id, manutencao_id").eq("token", t).maybeSingle()).data;
  if (!a?.motivo) return {};
  if (a.manutencao_id) {
    const m = (await db.from("manutencoes").select("de, ate").eq("id", a.manutencao_id).maybeSingle()).data;
    return m ? { motivo: a.motivo, bloqueio: "manutencao", mnt_de: m.de, mnt_ate: m.ate } : { motivo: a.motivo, bloqueio: "removido" };
  }
  if (a.bloqueio_id) {
    const x = (await db.from("bloqueios").select("id").eq("id", a.bloqueio_id).maybeSingle()).data;
    return { motivo: a.motivo, bloqueio: x ? "ok" : "removido" };
  }
  return { motivo: a.motivo };
}

Deno.serve(async req => {
  if (req.method === "OPTIONS") return new Response(null, { headers: CORS });
  if (req.method !== "POST") return json({ erro: "metodo" }, 405);
  try {
    const b = await req.json().catch(() => ({}));
    // ----- página do dono -----
    if (b?.acao) {
      const t = String(b.t || "");
      if (!UUID.test(t)) return json({ estado: "invalido" });
      if (b.acao === "ver") {
        const v = (await db.rpc("dono_aprovacao_ver", { tok: t })).data || { estado: "invalido" };
        // recusa já respondida pelo dono: a tela volta a mostrar o que ficou bloqueado no calendário dele (Rodrigo 2026-12-01)
        if (v?.estado === "recusada" && v?.resposta === "recusou") Object.assign(v, await bloqueioDaRecusa(t).catch(() => ({})));
        return json(v);
      }
      if (b.acao === "aprovar") {
        const { data: r, error } = await db.rpc("dono_aprovar", { tok: t });
        if (error) { console.error("aprovar", error.message); return json({ estado: "erro" }, 500); }
        if (r?.estado === "aprovou") {
          const nomeL = await nomeLancha(r.lancha), quando = `${dataLonga(r.data, "pt")} (${hora(r, "pt")})`, cli = primeiro(r.cliente);
          // a etiqueta do aviso de aprovação pendente: substitui o "esperando aprovação" no celular do administrador
          await push(await admins(), l => l === "en" ? { title: "Owner approved the booking", body: `${nomeL} · ${quando}${cli ? " · " + cli : ""}. The client moves on to payment.` }
            : l === "es" ? { title: "El dueño aprobó la reserva", body: `${nomeL} · ${quando}${cli ? " · " + cli : ""}. El cliente sigue al pago.` }
            : { title: "O dono aprovou a pré-reserva", body: `${nomeL} · ${quando}${cli ? " · " + cli : ""}. O cliente segue para o pagamento.` },
            "/login/?pedidos=1", `op_pedido-${refDe({ consulta_id: r.consulta ?? null, pedido_id: r.pedido })}`).catch(e => console.error("push admin", e));
          // pedido feito no site: o dono aprovou e o sinal foi liberado no pedido. Cria a central de pagamento e manda o link sozinho
          // no WhatsApp do cliente (mesmo envio do "Liberar pagamento" do app; Rodrigo 2026-11-24, Heber/Gratidão)
          if (r.pedido && +r.sinal > 0) {
            const srk = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
            const cAnt = (await db.from("pagamentos_pp").select("pedido, moeda").eq("pedido", r.pedido).maybeSingle()).data;
            const tinha = !!cAnt;
            // central em moeda estrangeira (cliente mudou data/horário): o valor convertido já foi atualizado na troca; chamar o
            // "link" em reais apagaria o PayPal e o valor em dólar/euro do cliente (revisão 2026-11-25)
            const lk = cAnt && cAnt.moeda && cAnt.moeda !== "BRL" ? { link: "central", wa: false } : await fetch(`${Deno.env.get("SUPABASE_URL")}/functions/v1/paypal-checkout`, { method: "POST",
              headers: { authorization: `Bearer ${srk}`, apikey: srk, "content-type": "application/json" },
              body: JSON.stringify({ acao: "link", pid: r.pedido, valor: +r.sinal, moeda: "BRL" }) })
              .then(x => x.json()).catch(e => (console.error("link pedido", e), null));
            console.log("link pedido", r.pedido, lk?.link ? "ok" : "falhou", lk?.wa ? "wa" : "sem_wa");
            // central que já existia (cliente mudou data/horário e está na página, que se atualiza sozinha): sem WhatsApp novo, tudo certo
            if (!lk?.link || (!tinha && !lk.wa)) await push(await admins(), () => ({ title: "Mande o link de pagamento", body: `${nomeL} · ${quando}${cli ? " · " + cli : ""}: o dono aprovou, mas o WhatsApp automático com o link não saiu. Toque em Liberar pagamento.` }),
              "/login/?pedidos=1", `op_link-p${r.pedido}`).catch(() => 0);
          }
          // pedido do Lucas virou pré-reserva: mesmo aviso de quando o administrador aprova (ele manda o link; senão o número oficial manda)
          if (r.pendente && !r.vendedor && !r.pedido) {
            const ops = await operadores();
            await push(ops, l => l === "en" ? { title: "Request approved: send the payment link", body: `${nomeL} · ${quando}${cli ? " · " + cli : ""}. The owner approved it.` }
              : l === "es" ? { title: "Pedido aprobado: manda el link de pago", body: `${nomeL} · ${quando}${cli ? " · " + cli : ""}. El dueño lo aprobó.` }
              : { title: "Pedido aprovado: mande o link de pagamento", body: `${nomeL} · ${quando}${cli ? " · " + cli : ""}. O dono aprovou.` },
              "/login/?pedidos=1", `op_aprovado-${r.bid}`).catch(e => console.error("push operador", e));
          }
        }
        // prazo real da pré-reserva que acabou de nascer (Rodrigo 2026-12-01): a tela mostra ao dono até quando o cliente tem para pagar
        // e que, sem pagamento, a lancha volta a ficar livre sozinha. Pedido do site agora também vira pré-reserva ao ser aprovado
        // (Rodrigo 2026-12-11); só fica sem prazo se a pré-reserva não nasceu (r.bid vazio).
        if (r?.estado === "aprovou") {
          const v = (await db.rpc("dono_aprovacao_ver", { tok: t }).then(x => x.data, () => null)) as Record<string, unknown> | null;
          return json({ estado: "aprovou", pago_ate: v?.pago_ate ?? null, sem_prazo: !!v?.sem_prazo || (!!r.pedido && !r.bid) });
        }
        return json(r?.estado === "aprovou" ? { estado: "aprovou" } : r?.estado === "erro" ? { estado: "erro", msg: r.msg } : (r || { estado: "invalido" }));
      }
      if (b.acao === "recusar") {
        // motivo da recusa (Rodrigo 2026-12-01): ocupado = bloqueia o horário; manutencao = manutenção até p_ate; outro = só o texto
        const motivo = ["ocupado", "manutencao", "outro"].includes(b.motivo) ? b.motivo : null;
        const ate = motivo === "manutencao" && typeof b.ate === "string" && /^\d{4}-\d{2}-\d{2}$/.test(b.ate)
          && new Date(b.ate + "T12:00:00Z").toISOString().slice(0, 10) === b.ate ? b.ate : null; // data que não existe derrubaria a recusa
        const obs = motivo === "outro" && typeof b.obs === "string" ? b.obs.replace(/[\u0000-\u001f\u007f]+/g, " ").replace(/\s+/g, " ").trim().slice(0, 200) || null : null;
        const { data: r, error } = await db.rpc("dono_recusar", { tok: t, p_motivo: motivo, p_ate: ate, p_obs: obs });
        if (error) { console.error("recusar", error.message); return json({ estado: "erro" }, 500); }
        if (r?.estado !== "recusou") return json(r || { estado: "invalido" });
        const nomeL = await nomeLancha(r.lancha);
        const cliente = await avisarCliente(r, nomeL, t).catch(e => (console.error("cliente", e), "falhou"));
        await db.from("aprovacoes_dono").update({ envio: "recusa:" + cliente }).eq("token", t);
        const quando = `${dataLonga(r.data, "pt")} (${hora(r, "pt")})`, cli = primeiro(r.nome);
        const avisado = ["texto", "modelo"].includes(cliente);
        const opsV = r.vendedor ? opcoesVendedor(r.opcoes) : [];
        // vendedor com opções prontas recebe um aviso só dele (abre a Área do vendedor com o botão de mandar ao cliente)
        const alvo = [...new Set([...(await admins()), ...(await operadores()), ...(r.vendedor && !opsV.length ? [r.vendedor] : [])])];
        if (opsV.length) {
          const nomes = opsV.map(o => `${o.nome} (${brl(o.preco)})`).join(" e ");
          await push([r.vendedor], () => ({ title: "O dono recusou a sua venda",
            body: `${nomeL} · ${quando}${cli ? " · " + cli : ""}: não está disponível. Já separamos ${nomes} com a sua mesma comissão. ` +
              (avisado ? "O cliente já recebeu as opções com o seu link." : "Toque para mandar ao cliente.") }),
            "/login/?vrec=" + r.pedido, `vend_recusa-${r.pedido}`).catch(e => console.error("push vendedor recusa", e));
        }
        const porque = r.motivo === "manutencao" ? "Motivo: manutenção. " : r.motivo === "ocupado" ? "Motivo: data ocupada. "
          : r.motivo === "outro" ? `Motivo: ${r.obs ? "\u201c" + r.obs + "\u201d" : "outro"}. ` : "";
        const blq = r.bloqueio === "ok" ? "Lancha bloqueada no horário. " : r.bloqueio === "manutencao" ? `Manutenção marcada até ${String(r.mnt_ate || "").split("-").reverse().join("/")}. ` : "";
        await push(alvo, () => ({ title: "O dono recusou a pré-reserva",
          body: `${nomeL} · ${quando}${cli ? " · " + cli : ""}: não está disponível. ` + porque + blq + (avisado ? `O cliente já foi avisado${(r.opcoes || []).length ? " com as opções livres" : ""}${opsV.length ? " e o link do vendedor" : ""}.` : opsV.length ? "O vendedor recebeu as opções livres com a comissão dele para mandar ao cliente." : r.vendedor ? "Avise o cliente." : "O cliente não recebeu o aviso automático: fale com ele.") }),
          "/login/?pedidos=1", `op_pedido-${refDe({ consulta_id: r.consulta ?? null, pedido_id: r.pedido })}`).catch(e => console.error("push recusa", e));
        return json({ estado: "recusou", motivo: r.motivo ?? null, bloqueio: r.bloqueio ?? null, mnt_de: r.mnt_de ?? null, mnt_ate: r.mnt_ate ?? null, passeios: r.passeios ?? 0 });
      }
      return json({ erro: "acao" }, 400);
    }
    // ----- cron (servidor) -----
    const { data: cfg } = await db.from("resgate_config").select("*").eq("id", 1).maybeSingle();
    if (!cfg?.chave || req.headers.get("x-chave") !== cfg.chave) return json({ erro: "nao" }, 401);
    if (b?.teste === "modelos") {
      const key = await d360Key(); const ts = key ? await modelos(key) : null;
      return json({ modelos: (ts || []).filter(x => [MOD_DONO, MOD_INDISP, MOD_FIM].includes(x?.name)).map(x => ({ name: x.name, language: x.language, status: x.status, category: x.category, rejected_reason: x.rejected_reason || null })) });
    }
    if (cfg.dono_aprov_ativo === false) return json({ ok: true, ativo: false });
    return json({ ok: true, ...(await avisarDonos(cfg)) });
  } catch (e) {
    console.error(e);
    return json({ erro: "falhou" }, 500);
  }
});
