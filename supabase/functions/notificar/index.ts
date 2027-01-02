// Búzios Lanchas: notificação no celular (Web Push).
// GET  -> { publica }  chave pública para o celular se inscrever
// POST { tipo: "aprovado", id: <bloqueio> }  (só o administrador) avisa os donos da lancha (no celular e por e-mail)
//                                             e manda ao cliente com conta o e-mail "reserva confirmada"
// POST { tipo: "fotos",    lancha: <slug> }  (o dono, depois de enviar fotos) avisa o administrador para aprovar
// POST { tipo: "pedido",   id: <pedido> }    (o próprio cliente, uma vez) avisa o administrador (no celular e por e-mail)
// POST { tipo: "marinheiro", id: <bloqueio> }  (administrador ou dono da lancha) avisa o marinheiro escolhido para pilotar (celular e e-mail)
// POST { tipo: "fotografo_novo", id: <user_id> }  (só o administrador) avisa quem virou fotógrafo do que falta no perfil (Rodrigo 2026-12-09)
// POST { tipo: "ajudante", id: <bloqueio> }  (só o administrador) avisa o ajudante escalado no passeio (celular e e-mail; sem nada do cliente) (Rodrigo 2026-12-06)
// POST { tipo: "recusou", id: <bloqueio> }  (o marinheiro que acabou de sair do passeio) avisa os donos da lancha e o administrador (celular e e-mail)
// POST { tipo: "embarque", id: <bloqueio>, antes?: <local antigo> }  (administrador, dono ou marinheiro fixo) avisa o cliente com conta que o local de embarque mudou;
//                       quando é o marinheiro fixo, avisa também o dono e o administrador (celular e e-mail)
// POST { tipo: "alterado", id: <alteração> }  (só o administrador, depois de aprovar ou de mudar pelo formulário) avisa o cliente com conta que a reserva mudou (antes e depois)
// POST { tipo: "avaliar", id: <bloqueio> }  (administrador; ou o dono, nos passeios de fora; depois de confirmar que o passeio aconteceu) pede a avaliação ao cliente (celular e e-mail)
// POST { tipo: "op_pedido", id: <consulta> }  (o operador ou o vendedor, logo depois de lançar o pedido) avisa o administrador para aprovar (celular e e-mail)
// POST { tipo: "op_pre", id: <bloqueio> }  (o operador, logo depois de lançar a Miss Bardot, que já vira pré-reserva) avisa o administrador (Rodrigo 2026-10-31)
// POST { tipo: "op_comprovante", id: <bloqueio> }  (o operador, logo depois de anexar o comprovante que o cliente mandou no WhatsApp) avisa o administrador para conferir
// POST { tipo: "op_alteracao", id: <alteração> }  (o operador, logo depois de pedir a alteração) avisa o administrador para aprovar (celular e e-mail)
// POST { tipo: "credito", id: <crédito>, acao: "novo" | "removido" }  (só o administrador) avisa o cliente com conta do crédito novo ou removido (celular e e-mail; o chat já foi escrito pelo banco)
// POST { tipo: "teste", ep? }                  avisa só quem chamou (com ep: só aquele aparelho)
// POST { tipo: "fim" }  (agendado a cada 15 min pelo pg_cron) quando um passeio termina: o da Búzios Lanchas se conclui sozinho e pede a avaliação ao cliente (Rodrigo 2026-11-18); o de fora avisa os donos,
//                       para ele confirmar que aconteceu (libera a avaliação do cliente). Cada passeio é avisado uma vez (tabela fim_avisos).
//                       Na mesma rodada avisa o cliente com conta 1 hora antes do início do passeio (celular e e-mail), com embarque, mapa e contatos
//                       (dono da lancha; nos passeios da Búzios Lanchas também a Búzios Lanchas). Uma vez por passeio (tabela inicio_avisos).
//                       E lembra os donos no app ~2 horas antes do passeio da Búzios Lanchas (cliente, WhatsApp, embarque, restante; tabela dono_inicio_avisos).
//                       Também avisa o cliente do crédito que vence em 30 dias e do crédito que venceu (chat, celular e e-mail; Rodrigo 2026-11-02).
//                       E avisa o cliente com conta quando a meia diária condicional se resolve (ficou em 4 horas ou voltou para a diária).
//                       E apaga a pré-reserva (valor lançado, sinal zero) que passou do prazo sem sinal (6 h, 2 h ou 1 h, conforme a distância até o passeio): a data volta livre no site e o administrador é avisado.
// As chaves do envio são criadas aqui mesmo na primeira vez e ficam em push_config (ninguém do app lê).
import webpush from "npm:web-push@3.6.7";
import { createClient } from "npm:@supabase/supabase-js@2.45.4";
import { criarWa, langCli, waNum } from "./wa_foto.ts";

const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
const primeiroNome = (s: unknown) => String(s || "").trim().split(/\s+/)[0] || "";
const CORS = { "access-control-allow-origin": "*", "access-control-allow-headers": "authorization, apikey, content-type, x-client-info", "access-control-allow-methods": "GET, POST, OPTIONS" };
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...CORS, "content-type": "application/json" } });
const b64u = (a: ArrayBuffer) => btoa(String.fromCharCode(...new Uint8Array(a))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");

let keys: { publica: string; privada: string } | null = null;
async function chaves() {
  if (keys) return keys;
  const { data } = await db.from("push_config").select("publica, privada").eq("id", 1).maybeSingle();
  if (data) return (keys = data);
  const k = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign"]);
  const novo = { id: 1, publica: b64u(await crypto.subtle.exportKey("raw", k.publicKey)), privada: (await crypto.subtle.exportKey("jwk", k.privateKey)).d! };
  await db.from("push_config").upsert(novo, { onConflict: "id", ignoreDuplicates: true });
  const { data: d2 } = await db.from("push_config").select("publica, privada").eq("id", 1).single();
  return (keys = d2!);
}

// quem trouxe a reserva (Rodrigo 2026-11-13): vendedor, parceiro, Lucas, dono, painel ou site. Só identificação.
// A origem vem da rpc origem_reserva (só service role); se ela falhar, o aviso sai igual, sem a linha.
const QUEM_ROT: Record<string, string> = { pt: "Quem trouxe", en: "Brought by", es: "Quién lo trajo" };
const QUEM_T: Record<string, Record<string, (n: string) => string>> = {
  pt: { vendedor: n => n ? `vendedor ${n}` : "vendedor", parceiro: n => n ? `parceiro ${n}` : "parceiro", lucas: () => "Lucas, pelo WhatsApp", dono: n => n ? `dono da lancha ${n}` : "dono da lancha", painel: () => "painel da Búzios Lanchas", site: () => "site, cliente direto" },
  en: { vendedor: n => n ? `seller ${n}` : "seller", parceiro: n => n ? `partner ${n}` : "partner", lucas: () => "Lucas, via WhatsApp", dono: n => n ? `boat owner ${n}` : "boat owner", painel: () => "Búzios Lanchas panel", site: () => "website, direct client" },
  es: { vendedor: n => n ? `vendedor ${n}` : "vendedor", parceiro: n => n ? `socio ${n}` : "socio", lucas: () => "Lucas, por WhatsApp", dono: n => n ? `dueño de la lancha ${n}` : "dueño de la lancha", painel: () => "panel de Búzios Lanchas", site: () => "sitio, cliente directo" },
};
const quemTxt = (o: any, l: string) => o?.tipo && QUEM_T[l]?.[o.tipo] ? QUEM_T[l][o.tipo](String(o.nome || "").trim()) : "";
const quemLinha = (p: any, l: string) => { const t = quemTxt(p.o, l); return t ? [`${QUEM_ROT[l]}: ${t}`] : []; };
async function origem(q: Record<string, number>) {
  try { const { data, error } = await db.rpc("origem_reserva", q); if (error) { console.error("origem", error.message); return null; } return data; }
  catch (e) { console.error("origem", e); return null; }
}

const SLOT: Record<string, Record<string, string>> = {
  pt: { manha: "manhã", tarde: "tarde", dia: "dia inteiro", noite: "noite" },
  en: { manha: "morning", tarde: "afternoon", dia: "full day", noite: "night" },
  es: { manha: "mañana", tarde: "tarde", dia: "día completo", noite: "noche" },
};
const dataBR = (d: string) => d.split("-").reverse().join("/");
// prazo curto do relançamento de pré-reserva vencida, pelo dia do passeio (Rodrigo 25/11: prazo curto se fala, para o cliente pagar rápido)
const PRZ: Record<string, Record<string, string>> = { pt: { m40: "40 minutos", h1: "1 hora", h2: "2 horas" }, en: { m40: "40 minutes", h1: "1 hour", h2: "2 hours" }, es: { m40: "40 minutos", h1: "1 hora", h2: "2 horas" } };
const przDe = (data: string) => { const hoje = new Date(Date.now() - 3 * 3600e3).toISOString().slice(0, 10); const n = Math.round((Date.parse(data + "T12:00:00Z") - Date.parse(hoje + "T12:00:00Z")) / 864e5); return n <= 0 ? "m40" : n === 1 ? "h1" : "h2"; };
const ROT_MAR: Record<string, Record<string, string>> = {
  pt: { mar_conf: "Confirmado", mar_alt: "Mudou", mar_vespera: "Amanhã", mar_inicio: "Hoje" },
  en: { mar_conf: "Confirmed", mar_alt: "Changed", mar_vespera: "Tomorrow", mar_inicio: "Today" },
  es: { mar_conf: "Confirmado", mar_alt: "Cambió", mar_vespera: "Mañana", mar_inicio: "Hoy" },
};
// uso das fotos escolhido pelo cliente (Rodrigo 2026-12-09): o fotógrafo sempre fica sabendo se pode repassar à Búzios Lanchas
const USO_F: Record<string, [string, string]> = { pt: ["Fotos exclusivas do cliente: não repasse para ninguém", "Fotos: o cliente autorizou a Búzios Lanchas a usar. Mande uma seleção para a Búzios"], en: ["Photos are exclusive to the client: do not share them", "Photos: the client allowed Búzios Lanchas to use them. Send a selection to Búzios"], es: ["Fotos exclusivas del cliente: no las compartas", "Fotos: el cliente autorizó a Búzios Lanchas a usarlas. Manda una selección a Búzios"] };
const USO_P: Record<string, [string, string]> = { pt: ["Fotos exclusivas do cliente", "Fotos: pode mandar para a Búzios"], en: ["Photos exclusive to client", "Photos: may send to Búzios"], es: ["Fotos exclusivas del cliente", "Fotos: puedes mandar a Búzios"] };
const usoF = (p: any, l: string) => typeof p.uso === "boolean" ? [USO_F[l][+p.uso]] : [];
const usoP = (p: any, l: string) => typeof p.uso === "boolean" ? [USO_P[l][+p.uso]] : [];
const TXT: Record<string, Record<string, (p: any) => { title: string; body: string }>> = {
  aprovado: {
    pt: p => ({ title: "Passeio novo na sua agenda", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.pt[p.horario] || p.horario}. A Búzios Lanchas confirmou o passeio.${p.jet ? ` Com jetski das ${p.jet}.` : ""}${p.semMar ? " Escolha quem vai pilotar." : ""}` }),
    en: p => ({ title: "New trip in your schedule", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.en[p.horario] || p.horario}. Búzios Lanchas confirmed the trip.${p.jet ? ` With a jet ski from ${p.jetEn}.` : ""}${p.semMar ? " Choose who will drive." : ""}` }),
    es: p => ({ title: "Paseo nuevo en tu agenda", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.es[p.horario] || p.horario}. Búzios Lanchas confirmó el paseo.${p.jet ? ` Con moto de agua de ${p.jetEs}.` : ""}${p.semMar ? " Elige quién va a pilotar." : ""}` }),
  },
  // dono do jetski (revisão 2026-11-15): passeio confirmado com o jetski dele
  jetski: {
    pt: p => ({ title: "Jetski reservado", body: `${p.lancha} · ${dataBR(p.data)} · jetski das ${p.jet}. Leve o jetski até a lancha nesse horário. Você recebe o valor inteiro quando o passeio começa.` }),
    en: p => ({ title: "Jet ski booked", body: `${p.lancha} · ${dataBR(p.data)} · jet ski from ${p.jetEn}. Take the jet ski to the boat at that time. You get the full amount when the tour starts.` }),
    es: p => ({ title: "Moto de agua reservada", body: `${p.lancha} · ${dataBR(p.data)} · moto de agua de ${p.jetEs}. Lleva la moto hasta la lancha en ese horario. Recibes el valor entero cuando empieza el paseo.` }),
  },
  pedido: {
    pt: p => ({ title: "Pedido novo pelo site", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.pt[p.horario] || p.horario} · ${p.pessoas} pessoas` }),
    en: p => ({ title: "New request from the website", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.en[p.horario] || p.horario} · ${p.pessoas} people` }),
    es: p => ({ title: "Pedido nuevo desde el sitio", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.es[p.horario] || p.horario} · ${p.pessoas} personas` }),
  },
  op_pedido: {
    pt: p => ({ title: p.quem ? `Venda nova de ${p.quem}: aprovar` : "Pedido novo do Lucas: aprovar", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.pt[p.horario] || p.horario} · ${p.pessoas} pessoas${p.cliente ? " · " + p.cliente : ""}` }),
    en: p => ({ title: p.quem ? `New sale from ${p.quem}: approve` : "New request from Lucas: approve", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.en[p.horario] || p.horario} · ${p.pessoas} people${p.cliente ? " · " + p.cliente : ""}` }),
    es: p => ({ title: p.quem ? `Venta nueva de ${p.quem}: aprobar` : "Pedido nuevo de Lucas: aprobar", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.es[p.horario] || p.horario} · ${p.pessoas} personas${p.cliente ? " · " + p.cliente : ""}` }),
  },
  op_pre: {
    pt: p => ({ title: "Pré-reserva do Lucas", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.pt[p.horario] || p.horario} · ${p.pessoas} pessoas${p.cliente ? " · " + p.cliente : ""}. Esperando o sinal.` }),
    en: p => ({ title: "Pre-booking by Lucas", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.en[p.horario] || p.horario} · ${p.pessoas} people${p.cliente ? " · " + p.cliente : ""}. Waiting for the deposit.` }),
    es: p => ({ title: "Pre-reserva de Lucas", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.es[p.horario] || p.horario} · ${p.pessoas} personas${p.cliente ? " · " + p.cliente : ""}. Esperando la seña.` }),
  },
  op_comprovante: {
    pt: p => ({ title: "Comprovante anexado pelo Lucas: conferir", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.pt[p.horario] || p.horario}${p.cliente ? " · " + p.cliente : ""}. Confira o Pix e preencha o sinal.` }),
    en: p => ({ title: "Receipt attached by Lucas: check", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.en[p.horario] || p.horario}${p.cliente ? " · " + p.cliente : ""}. Check the Pix and enter the deposit.` }),
    es: p => ({ title: "Comprobante adjuntado por Lucas: revisar", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.es[p.horario] || p.horario}${p.cliente ? " · " + p.cliente : ""}. Revisa el Pix y carga la seña.` }),
  },
  op_alteracao: {
    pt: p => ({ title: "Alteração pedida pelo Lucas: aprovar", body: `${p.lancha} · ${dataBR(p.data)}${p.cliente ? " · " + p.cliente : ""}` }),
    en: p => ({ title: "Change requested by Lucas: approve", body: `${p.lancha} · ${dataBR(p.data)}${p.cliente ? " · " + p.cliente : ""}` }),
    es: p => ({ title: "Cambio pedido por Lucas: aprobar", body: `${p.lancha} · ${dataBR(p.data)}${p.cliente ? " · " + p.cliente : ""}` }),
  },
  fim: {
    pt: p => ({ title: "Passeio terminou: confirme", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.pt[p.horario] || p.horario}${p.cliente ? " · " + p.cliente : ""}. ${p.fora ? "Confirme que foi concluído e que não há saldo pendente para o cliente poder avaliar." : "Confirme que aconteceu para o cliente poder avaliar."}${p.com ? ` 💼 Comissão de ${p.com.nome}: ${COMV(p)}.` : ""}` }),
    en: p => ({ title: "Trip ended: please confirm", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.en[p.horario] || p.horario}${p.cliente ? " · " + p.cliente : ""}. ${p.fora ? "Confirm it was completed with no balance due so the client can rate it." : "Confirm it happened so the client can rate it."}${p.com ? ` 💼 Commission for ${p.com.nome}: ${COMV(p)}.` : ""}` }),
    es: p => ({ title: "Paseo terminado: confirma", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.es[p.horario] || p.horario}${p.cliente ? " · " + p.cliente : ""}. ${p.fora ? "Confirma que se completó y que no hay saldo pendiente para que el cliente pueda evaluar." : "Confirma que ocurrió para que el cliente pueda evaluar."}${p.com ? ` 💼 Comisión de ${p.com.nome}: ${COMV(p)}.` : ""}` }),
  },
  venceu_cli: {
    pt: p => ({ title: "Prazo do sinal encerrado", body: `${p.lancha} · ${dataBR(p.data)}: o prazo para pagar o sinal terminou, e a lancha voltou a ficar disponível para outras pessoas. Ainda tem interesse? Se quiser, liberamos um novo prazo curto para o pagamento.` }),
    en: p => ({ title: "Deposit deadline ended", body: `${p.lancha} · ${dataBR(p.data)}: the deadline to pay the deposit has ended, and the boat is available to other people again. Still interested? If you like, we can give you a new short deadline to pay.` }),
    es: p => ({ title: "Plazo de la seña terminado", body: `${p.lancha} · ${dataBR(p.data)}: terminó el plazo para pagar la seña, y la lancha volvió a quedar disponible para otras personas. ¿Todavía te interesa? Si quieres, te damos un nuevo plazo corto para el pago.` }),
  },
  venceu: {
    pt: p => ({ title: "Pré-reserva vencida", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.pt[p.horario] || p.horario}${p.cliente ? " · " + p.cliente : ""}. O sinal não entrou no prazo: a data voltou a ficar livre no site.` }),
    en: p => ({ title: "Hold expired", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.en[p.horario] || p.horario}${p.cliente ? " · " + p.cliente : ""}. No deposit within the deadline: the date is free again on the website.` }),
    es: p => ({ title: "Pre-reserva vencida", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.es[p.horario] || p.horario}${p.cliente ? " · " + p.cliente : ""}. La seña no entró en el plazo: la fecha volvió a quedar libre en el sitio.` }),
  },
  marinheiro: {
    pt: p => ({ title: "Você vai pilotar", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.pt[p.horario] || p.horario}. Toque para ver o passeio.` }),
    en: p => ({ title: "You will drive", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.en[p.horario] || p.horario}. Tap to see the trip.` }),
    es: p => ({ title: "Vas a pilotar", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.es[p.horario] || p.horario}. Toca para ver el paseo.` }),
  },
  // fotógrafo de última hora (Rodrigo 2026-12-09): pedido urgente para o fotógrafo; resposta para o cliente
  foto_urg: {
    pt: p => ({ title: `Pedido urgente: ${p.lancha} ${p.quando}`, body: `Um cliente quer fotógrafo para hoje/amanhã. Responda no app até ${p.ate}: aceitar ou recusar.` }),
    en: p => ({ title: `Urgent request: ${p.lancha} ${p.quando}`, body: `A client wants a photographer at short notice. Answer in the app by ${p.ate}: accept or decline.` }),
    es: p => ({ title: `Pedido urgente: ${p.lancha} ${p.quando}`, body: `Un cliente quiere fotógrafo con poca antelación. Responde en la app hasta las ${p.ate}: aceptar o rechazar.` }),
  },
  foto_urg_ok: {
    pt: p => ({ title: "Fotógrafo confirmado: falta pagar", body: `${p.foto} pode ir no seu passeio na ${p.lancha}. Pague ${p.valor} por Pix até ${p.ate} para garantir.` }),
    en: p => ({ title: "Photographer confirmed: payment pending", body: `${p.foto} can join your tour on ${p.lancha}. Pay ${p.valor} by Pix by ${p.ate} to secure it.` }),
    es: p => ({ title: "Fotógrafo confirmado: falta pagar", body: `${p.foto} puede ir en tu paseo en ${p.lancha}. Paga ${p.valor} por Pix hasta las ${p.ate} para asegurarlo.` }),
  },
  foto_urg_nao: {
    pt: p => ({ title: "Fotógrafo indisponível", body: `Infelizmente não foi possível confirmar o fotógrafo para o seu passeio na ${p.lancha}. Nada foi cobrado, e a sua reserva da lancha segue normal.` }),
    en: p => ({ title: "Photographer unavailable", body: `Unfortunately we couldn't confirm the photographer for your tour on ${p.lancha}. Nothing was charged and your boat booking stays as it is.` }),
    es: p => ({ title: "Fotógrafo no disponible", body: `Lamentablemente no fue posible confirmar el fotógrafo para tu paseo en ${p.lancha}. No se cobró nada y tu reserva de la lancha sigue normal.` }),
  },
  // "Tornar fotógrafo" (Rodrigo 2026-12-09): avisa a pessoa do que falta para o perfil aparecer no site
  foto_novo: {
    pt: () => ({ title: "Você agora é fotógrafo da Búzios Lanchas", body: "Complete o seu perfil no app: foto do rosto, diária, pacote e 2 exemplos do seu trabalho. Sem isso o perfil não aparece no site." }),
    en: () => ({ title: "You are now a Búzios Lanchas photographer", body: "Complete your profile in the app: face photo, daily rate, package and 2 samples of your work. Without them it won't show on the site." }),
    es: () => ({ title: "Ahora eres fotógrafo de Búzios Lanchas", body: "Completa tu perfil en la app: foto de tu rostro, tarifa, paquete y 2 ejemplos de tu trabajo. Sin eso tu perfil no aparece en el sitio." }),
  },
  ajudante: {
    pt: p => ({ title: "Você foi escalado como ajudante", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.pt[p.horario] || p.horario}. Toque para ver o passeio.` }),
    en: p => ({ title: "You were assigned as deckhand", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.en[p.horario] || p.horario}. Tap to see the trip.` }),
    es: p => ({ title: "Te asignaron como ayudante", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.es[p.horario] || p.horario}. Toca para ver el paseo.` }),
  },
  fotos: {
    pt: p => ({ title: "Fotos novas para aprovar", body: `${p.lancha}: ${p.n} foto${p.n > 1 ? "s" : ""} esperando a sua aprovação. Toque para ver.` }),
    en: p => ({ title: "New photos to approve", body: `${p.lancha}: ${p.n} photo${p.n > 1 ? "s" : ""} waiting for your approval. Tap to see.` }),
    es: p => ({ title: "Fotos nuevas para aprobar", body: `${p.lancha}: ${p.n} foto${p.n > 1 ? "s" : ""} esperando tu aprobación. Toca para ver.` }),
  },
  emb_mar: {
    pt: p => ({ title: "Marinheiro mudou o embarque", body: `${p.nome} mudou o embarque da ${p.lancha} · ${dataBR(p.data)} · ${SLOT.pt[p.horario] || p.horario} para ${p.embarque}${p.cliente ? " · " + p.cliente : ""}.` }),
    en: p => ({ title: "Skipper changed the boarding place", body: `${p.nome} changed ${p.lancha}'s boarding · ${dataBR(p.data)} · ${SLOT.en[p.horario] || p.horario} to ${p.embarque}${p.cliente ? " · " + p.cliente : ""}.` }),
    es: p => ({ title: "El marinero cambió el embarque", body: `${p.nome} cambió el embarque de ${p.lancha} · ${dataBR(p.data)} · ${SLOT.es[p.horario] || p.horario} a ${p.embarque}${p.cliente ? " · " + p.cliente : ""}.` }),
  },
  recusou: {
    pt: p => ({ title: "Marinheiro saiu do passeio", body: `${p.nome} não vai poder pilotar a ${p.lancha} · ${dataBR(p.data)} · ${SLOT.pt[p.horario] || p.horario}. Escolha outro marinheiro.` }),
    en: p => ({ title: "Skipper left the trip", body: `${p.nome} can't drive ${p.lancha} · ${dataBR(p.data)} · ${SLOT.en[p.horario] || p.horario}. Choose another skipper.` }),
    es: p => ({ title: "El marinero dejó el paseo", body: `${p.nome} no podrá pilotar ${p.lancha} · ${dataBR(p.data)} · ${SLOT.es[p.horario] || p.horario}. Elige otro marinero.` }),
  },
  embarque: {
    pt: p => ({ title: "Novo local de embarque", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.pt[p.horario] || p.horario}: o embarque agora é em ${p.embarque}.` }),
    en: p => ({ title: "New boarding place", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.en[p.horario] || p.horario}: boarding is now at ${p.embarque}.` }),
    es: p => ({ title: "Nuevo lugar de embarque", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.es[p.horario] || p.horario}: el embarque ahora es en ${p.embarque}.` }),
  },
  alterado: {
    pt: p => ({ title: "Sua reserva foi alterada", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.pt[p.horario] || p.horario}. O sinal continua valendo. Toque para ver.` }),
    en: p => ({ title: "Your booking was changed", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.en[p.horario] || p.horario}. Your deposit is still valid. Tap to see.` }),
    es: p => ({ title: "Tu reserva fue cambiada", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.es[p.horario] || p.horario}. La seña sigue valiendo. Toca para ver.` }),
  },
  avaliar: {
    pt: p => ({ title: "Como foi o seu passeio?", body: `Avalie a ${p.lancha} no Google e depois o marinheiro. Leva menos de 1 minuto.${p.cup ? ` Avalie o marinheiro e ganhe um cupom de desconto ${p.cup.site ? "para o seu próximo passeio com a gente, em qualquer embarcação" : "para o seu próximo passeio nesta mesma lancha"}.` : ""}` }),
    en: p => ({ title: "How was your tour?", body: `Review ${p.lancha} on Google, then rate the skipper. It takes less than a minute.${p.cup ? ` Rate the skipper and get a discount coupon ${p.cup.site ? "for your next tour with us, on any boat" : "for your next tour on this same boat"}.` : ""}` }),
    es: p => ({ title: "¿Cómo fue tu paseo?", body: `Evalúa ${p.lancha} en Google y después al marinero. Lleva menos de 1 minuto.${p.cup ? ` Califica al marinero y gana un cupón de descuento ${p.cup.site ? "para tu próximo paseo con nosotros, en cualquier embarcación" : "para tu próximo paseo en esta misma lancha"}.` : ""}` }),
  },
  inicio: {
    pt: p => ({ title: "Seu passeio começa em breve", body: `${p.lancha} · ${p.hora}${p.embarque ? " · Embarque: " + p.embarque : ""}. Toque para ver o local e os contatos.` }),
    en: p => ({ title: "Your tour starts soon", body: `${p.lancha} · ${p.hora}${p.embarque ? " · Boarding: " + p.embarque : ""}. Tap to see the place and contacts.` }),
    es: p => ({ title: "Tu paseo empieza pronto", body: `${p.lancha} · ${p.hora}${p.embarque ? " · Embarque: " + p.embarque : ""}. Toca para ver el lugar y los contactos.` }),
  },
  avisarCli: {
    pt: p => ({ title: "Avise o cliente: passeio em breve", body: `${p.cliente || "Cliente"} · ${p.lancha} · ${p.hora}. Ele ainda não tem conta no app: toque para mandar o aviso no WhatsApp.` }),
    en: p => ({ title: "Tell the client: tour soon", body: `${p.cliente || "Client"} · ${p.lancha} · ${p.hora}. They have no app account yet: tap to send the reminder on WhatsApp.` }),
    es: p => ({ title: "Avisa al cliente: paseo pronto", body: `${p.cliente || "Cliente"} · ${p.lancha} · ${p.hora}. Todavía no tiene cuenta en la app: toca para mandar el aviso por WhatsApp.` }),
  },
  // avisos ao marinheiro (Rodrigo 2026-12-01): confirmado, alterado, véspera e ~2 h antes, com data, horário e embarque
  // fotógrafo (Rodrigo 2026-12-09): passeio confirmado com data, horário, embarque e o contato do cliente; o cliente recebe o contato do fotógrafo
  // barman (Rodrigo 2026-12-16): a empresa recebe o passeio confirmado, mudanças, véspera (com lembrete de escolher quem vai) e ~2 h antes; o cliente recebe o contato da empresa
  // mercado parceiro (Rodrigo 2026-12-18, Duo Market): o mercado recebe a entrega paga, mudanças, véspera, dia e "falta marcar entregue"; o cliente recebe o contato
  merc_conf: {
    pt: p => ({ title: `Entrega paga: ${p.lancha}`, body: [`${dataBR(p.data)} · entregar até ${p.ate} (passeio ${p.hor.pt})`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), `Levar: ${p.itens}`, `Você recebe ${p.neto}`].join(" · ") }),
    en: p => ({ title: `Paid delivery: ${p.lancha}`, body: [`${dataBR(p.data)} · deliver by ${p.ate} (tour ${p.hor.en})`, ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), `Bring: ${p.itens}`, `You receive ${p.neto}`].join(" · ") }),
    es: p => ({ title: `Entrega pagada: ${p.lancha}`, body: [`${dataBR(p.data)} · entregar hasta ${p.ate} (paseo ${p.hor.es})`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), `Llevar: ${p.itens}`, `Recibes ${p.neto}`].join(" · ") }),
  },
  merc_alt: {
    pt: p => ({ title: `Entrega mudou: ${p.lancha}`, body: [`Agora: ${dataBR(p.data)} · ${p.hor.pt}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : [])].join(" · ") }),
    en: p => ({ title: `Delivery changed: ${p.lancha}`, body: [`Now: ${dataBR(p.data)} · ${p.hor.en}`, ...(p.embarque ? [`Boarding: ${p.embarque}`] : [])].join(" · ") }),
    es: p => ({ title: `La entrega cambió: ${p.lancha}`, body: [`Ahora: ${dataBR(p.data)} · ${p.hor.es}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : [])].join(" · ") }),
  },
  merc_vespera: {
    pt: p => ({ title: `Amanhã: entrega na ${p.lancha}`, body: [`entregar até ${p.ate} (passeio ${p.hor.pt})`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), `Levar: ${p.itens}`].join(" · ") }),
    en: p => ({ title: `Tomorrow: delivery to ${p.lancha}`, body: [`deliver by ${p.ate} (tour ${p.hor.en})`, ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), `Bring: ${p.itens}`].join(" · ") }),
    es: p => ({ title: `Mañana: entrega en ${p.lancha}`, body: [`entregar hasta ${p.ate} (paseo ${p.hor.es})`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), `Llevar: ${p.itens}`].join(" · ") }),
  },
  merc_hoje: {
    pt: p => ({ title: `Hoje: entrega na ${p.lancha}`, body: [p.hor.pt, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), "Chegue ao embarque 15 min antes e entregue ao cliente"].join(" · ") }),
    en: p => ({ title: `Today: delivery to ${p.lancha}`, body: [p.hor.en, ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), "Be at boarding 15 min early and hand it to the client"].join(" · ") }),
    es: p => ({ title: `Hoy: entrega en ${p.lancha}`, body: [p.hor.es, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), "Llega al embarque 15 min antes y entrégalo al cliente"].join(" · ") }),
  },
  merc_falta: {
    pt: p => ({ title: `Marque a entrega: ${p.lancha}`, body: `O passeio de ${dataBR(p.data)} já começou. Se entregou, toque em Marcar entregue para receber.` }),
    en: p => ({ title: `Mark the delivery: ${p.lancha}`, body: `The ${dataBR(p.data)} tour has started. If you delivered, tap Mark delivered to get paid.` }),
    es: p => ({ title: `Marca la entrega: ${p.lancha}`, body: `El paseo del ${dataBR(p.data)} ya empezó. Si entregaste, toca Marcar entregado para recibir.` }),
  },
  merc_adm: {
    pt: p => ({ title: "Bebidas sem entrega marcada ⚠️", body: `${p.merc} ainda não marcou a entrega na ${p.lancha} (${dataBR(p.data)}). Confira com o mercado e o marinheiro.` }),
    en: p => ({ title: "Drinks not marked delivered ⚠️", body: `${p.merc} hasn't marked the delivery on ${p.lancha} (${dataBR(p.data)}).` }),
    es: p => ({ title: "Bebidas sin entrega marcada ⚠️", body: `${p.merc} todavía no marcó la entrega en ${p.lancha} (${dataBR(p.data)}).` }),
  },
  merc_cli_amanha: {
    pt: p => ({ title: `Amanhã: seu pedido no ${p.merc}`, body: `Entrega no embarque${p.embarque ? ` (${p.embarque})` : ""}. Chegue até ${p.ate}, 15 min antes do passeio.` }),
    en: p => ({ title: `Tomorrow: your ${p.merc} order`, body: `Handed to you at boarding${p.embarque ? ` (${p.embarque})` : ""}. Arrive by ${p.ate}, 15 min before the tour.` }),
    es: p => ({ title: `Mañana: tu pedido de ${p.merc}`, body: `Entrega en el embarque${p.embarque ? ` (${p.embarque})` : ""}. Llega antes de las ${p.ate}, 15 min antes del paseo.` }),
  },
  merc_cli_hoje: {
    pt: p => ({ title: `Hoje: seu pedido no ${p.merc}`, body: `Chegue ao embarque até ${p.ate} para receber. Não se atrase: o marinheiro te aguarda na lancha.` }),
    en: p => ({ title: `Today: your ${p.merc} order`, body: `Be at boarding by ${p.ate} to receive it. Don't be late: the skipper waits for you on the boat.` }),
    es: p => ({ title: `Hoy: tu pedido de ${p.merc}`, body: `Llega al embarque antes de las ${p.ate} para recibirlo. No te atrases: el marinero te espera en la lancha.` }),
  },
  merc_cli: {
    pt: p => ({ title: `Seu pedido no ${p.merc}`, body: `Chegue ao embarque 15 min antes para receber.${p.wa ? ` WhatsApp: ${p.wa}` : ""}` }),
    en: p => ({ title: `Your order with ${p.merc}`, body: `Arrive at boarding 15 min early to receive it.${p.wa ? ` WhatsApp: ${p.wa}` : ""}` }),
    es: p => ({ title: `Tu pedido en ${p.merc}`, body: `Llega al embarque 15 min antes para recibirlo.${p.wa ? ` WhatsApp: ${p.wa}` : ""}` }),
  },
  bar_conf: {
    pt: p => ({ title: `Passeio com barman: ${p.lancha}`, body: [`${dataBR(p.data)} · ${p.hor.pt}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.pessoas ? [`${p.pessoas} pessoas`] : []), p.itens ? `Levar: ${p.itens}` : "Só o serviço: o cliente leva as bebidas"].join(" · ") }),
    en: p => ({ title: `Tour with bartender: ${p.lancha}`, body: [`${dataBR(p.data)} · ${p.hor.en}`, ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), ...(p.pessoas ? [`${p.pessoas} people`] : []), p.itens ? `Bring: ${p.itens}` : "Service only: the client brings the drinks"].join(" · ") }),
    es: p => ({ title: `Paseo con barman: ${p.lancha}`, body: [`${dataBR(p.data)} · ${p.hor.es}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.pessoas ? [`${p.pessoas} personas`] : []), p.itens ? `Llevar: ${p.itens}` : "Solo el servicio: el cliente lleva las bebidas"].join(" · ") }),
  },
  bar_alt: {
    pt: p => ({ title: `Passeio mudou: ${p.lancha}`, body: [`Agora: ${dataBR(p.data)} · ${p.hor.pt}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : [])].join(" · ") }),
    en: p => ({ title: `Tour changed: ${p.lancha}`, body: [`Now: ${dataBR(p.data)} · ${p.hor.en}`, ...(p.embarque ? [`Boarding: ${p.embarque}`] : [])].join(" · ") }),
    es: p => ({ title: `El paseo cambió: ${p.lancha}`, body: [`Ahora: ${dataBR(p.data)} · ${p.hor.es}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : [])].join(" · ") }),
  },
  bar_vespera: {
    pt: p => ({ title: `Amanhã: ${p.lancha}`, body: [p.hor.pt, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.itens ? [`Levar: ${p.itens}`] : []), ...(p.falta ? ["Falta escolher no app quem da equipe vai"] : [])].join(" · ") }),
    en: p => ({ title: `Tomorrow: ${p.lancha}`, body: [p.hor.en, ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), ...(p.itens ? [`Bring: ${p.itens}`] : []), ...(p.falta ? ["Choose in the app who from your team goes"] : [])].join(" · ") }),
    es: p => ({ title: `Mañana: ${p.lancha}`, body: [p.hor.es, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.itens ? [`Llevar: ${p.itens}`] : []), ...(p.falta ? ["Falta elegir en la app quién del equipo va"] : [])].join(" · ") }),
  },
  bar_inicio: {
    pt: p => ({ title: `Hoje: ${p.lancha}`, body: [p.hor.pt, ...(p.embarque ? [`Embarque: ${p.embarque}`] : [])].join(" · ") }),
    en: p => ({ title: `Today: ${p.lancha}`, body: [p.hor.en, ...(p.embarque ? [`Boarding: ${p.embarque}`] : [])].join(" · ") }),
    es: p => ({ title: `Hoy: ${p.lancha}`, body: [p.hor.es, ...(p.embarque ? [`Embarque: ${p.embarque}`] : [])].join(" · ") }),
  },
  bar_cli: {
    pt: p => ({ title: "Seu barman do passeio", body: `${p.bar} vai mandar um barman para o seu passeio na ${p.lancha}.${p.itens ? "" : " Lembre de levar as bebidas."}${p.wa ? ` WhatsApp da empresa: ${p.wa}` : ""}` }),
    en: p => ({ title: "Your tour bartender", body: `${p.bar} will send a bartender for your tour on ${p.lancha}.${p.itens ? "" : " Remember to bring the drinks."}${p.wa ? ` Company WhatsApp: ${p.wa}` : ""}` }),
    es: p => ({ title: "Tu barman del paseo", body: `${p.bar} va a mandar un barman para tu paseo en ${p.lancha}.${p.itens ? "" : " Recuerda llevar las bebidas."}${p.wa ? ` WhatsApp de la empresa: ${p.wa}` : ""}` }),
  },
  foto_conf: {
    pt: p => ({ title: `Passeio confirmado: ${p.lancha}`, body: [`${dataBR(p.data)} · ${p.hor.pt}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...usoP(p, "pt")].join(" · ") }),
    en: p => ({ title: `Tour confirmed: ${p.lancha}`, body: [`${dataBR(p.data)} · ${p.hor.en}`, ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), ...(p.cliente ? [`Client: ${p.cliente}`] : []), ...usoP(p, "en")].join(" · ") }),
    es: p => ({ title: `Paseo confirmado: ${p.lancha}`, body: [`${dataBR(p.data)} · ${p.hor.es}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...usoP(p, "es")].join(" · ") }),
  },
  foto_alt: {
    pt: p => ({ title: `Passeio mudou: ${p.lancha}`, body: [`Agora: ${dataBR(p.data)} · ${p.hor.pt}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...usoP(p, "pt")].join(" · ") }),
    en: p => ({ title: `Tour changed: ${p.lancha}`, body: [`Now: ${dataBR(p.data)} · ${p.hor.en}`, ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), ...usoP(p, "en")].join(" · ") }),
    es: p => ({ title: `El paseo cambió: ${p.lancha}`, body: [`Ahora: ${dataBR(p.data)} · ${p.hor.es}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...usoP(p, "es")].join(" · ") }),
  },
  foto_vespera: {
    pt: p => ({ title: `Amanhã: ${p.lancha}`, body: [p.hor.pt, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...usoP(p, "pt"), ...(p.falta ? ["Falta escolher no app quem da equipe vai"] : [])].join(" · ") }),
    en: p => ({ title: `Tomorrow: ${p.lancha}`, body: [p.hor.en, ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), ...usoP(p, "en"), ...(p.falta ? ["Choose in the app who from your team goes"] : [])].join(" · ") }),
    es: p => ({ title: `Mañana: ${p.lancha}`, body: [p.hor.es, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...usoP(p, "es"), ...(p.falta ? ["Falta elegir en la app quién del equipo va"] : [])].join(" · ") }),
  },
  foto_inicio: {
    pt: p => ({ title: `Hoje: ${p.lancha}`, body: [p.hor.pt, ...(p.embarque ? [`Embarque: ${p.embarque}`] : [])].join(" · ") }),
    en: p => ({ title: `Today: ${p.lancha}`, body: [p.hor.en, ...(p.embarque ? [`Boarding: ${p.embarque}`] : [])].join(" · ") }),
    es: p => ({ title: `Hoy: ${p.lancha}`, body: [p.hor.es, ...(p.embarque ? [`Embarque: ${p.embarque}`] : [])].join(" · ") }),
  },
  foto_cli: {
    pt: p => p.emp ? ({ title: "Sua empresa de fotografia", body: `${p.foto} vai mandar um fotógrafo para o seu passeio na ${p.lancha}. Ele embarca e desembarca junto com vocês.${p.wa ? ` WhatsApp da empresa: ${p.wa}` : ""}` }) : ({ title: "Seu fotógrafo do passeio", body: `${p.foto} vai embarcar com vocês na ${p.lancha} e desembarca no mesmo local.${p.wa ? ` WhatsApp: ${p.wa}` : ""}` }),
    en: p => p.emp ? ({ title: "Your photography company", body: `${p.foto} will send a photographer for your tour on ${p.lancha}. They board and get off with you.${p.wa ? ` Company WhatsApp: ${p.wa}` : ""}` }) : ({ title: "Your tour photographer", body: `${p.foto} will board ${p.lancha} with you and get off at the same place.${p.wa ? ` WhatsApp: ${p.wa}` : ""}` }),
    es: p => p.emp ? ({ title: "Tu empresa de fotografía", body: `${p.foto} va a mandar un fotógrafo para tu paseo en ${p.lancha}. Embarca y desembarca con ustedes.${p.wa ? ` WhatsApp de la empresa: ${p.wa}` : ""}` }) : ({ title: "Tu fotógrafo del paseo", body: `${p.foto} va a embarcar con ustedes en ${p.lancha} y desembarca en el mismo lugar.${p.wa ? ` WhatsApp: ${p.wa}` : ""}` }),
  },
  mar_conf: {
    pt: p => ({ title: `Passeio confirmado: ${p.lancha}`, body: [`${dataBR(p.data)} · ${p.hor.pt}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.pessoas ? [`${p.pessoas} pessoas`] : [])].join(" · ") }),
    en: p => ({ title: `Tour confirmed: ${p.lancha}`, body: [`${dataBR(p.data)} · ${p.hor.en}`, ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), ...(p.pessoas ? [`${p.pessoas} people`] : [])].join(" · ") }),
    es: p => ({ title: `Paseo confirmado: ${p.lancha}`, body: [`${dataBR(p.data)} · ${p.hor.es}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.pessoas ? [`${p.pessoas} personas`] : [])].join(" · ") }),
  },
  // vários avisos ao mesmo marinheiro/ajudante na mesma rodada (ex.: escalado em 14 passeios de uma vez, 2026-12-07): um aviso só com a lista
  mar_lista: {
    pt: p => ({ title: `Sua agenda de passeios (${p.total})`, body: p.itens.map((i: any) => i.t === "mais" ? `e mais ${i.n} no app` : `${ROT_MAR.pt[i.t]}: ${i.lancha} ${dataBR(i.data).slice(0, 5)} ${i.hor.pt}`).join(" · ") }),
    en: p => ({ title: `Your tour schedule (${p.total})`, body: p.itens.map((i: any) => i.t === "mais" ? `and ${i.n} more in the app` : `${ROT_MAR.en[i.t]}: ${i.lancha} ${dataBR(i.data).slice(0, 5)} ${i.hor.en}`).join(" · ") }),
    es: p => ({ title: `Tu agenda de paseos (${p.total})`, body: p.itens.map((i: any) => i.t === "mais" ? `y ${i.n} más en la app` : `${ROT_MAR.es[i.t]}: ${i.lancha} ${dataBR(i.data).slice(0, 5)} ${i.hor.es}`).join(" · ") }),
  },
  mar_alt: {
    pt: p => ({ title: `Passeio mudou: ${p.lancha}`, body: [`Agora: ${dataBR(p.data)} · ${p.hor.pt}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : [])].join(" · ") }),
    en: p => ({ title: `Tour changed: ${p.lancha}`, body: [`Now: ${dataBR(p.data)} · ${p.hor.en}`, ...(p.embarque ? [`Boarding: ${p.embarque}`] : [])].join(" · ") }),
    es: p => ({ title: `El paseo cambió: ${p.lancha}`, body: [`Ahora: ${dataBR(p.data)} · ${p.hor.es}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : [])].join(" · ") }),
  },
  mar_vespera: {
    pt: p => ({ title: `Amanhã: ${p.lancha}`, body: [p.hor.pt, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.pessoas ? [`${p.pessoas} pessoas`] : [])].join(" · ") }),
    en: p => ({ title: `Tomorrow: ${p.lancha}`, body: [p.hor.en, ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), ...(p.pessoas ? [`${p.pessoas} people`] : [])].join(" · ") }),
    es: p => ({ title: `Mañana: ${p.lancha}`, body: [p.hor.es, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.pessoas ? [`${p.pessoas} personas`] : [])].join(" · ") }),
  },
  mar_inicio: {
    pt: p => ({ title: `Passeio hoje: ${p.lancha}`, body: [p.hor.pt, ...(p.embarque ? [`Embarque: ${p.embarque}`] : [])].join(" · ") }),
    en: p => ({ title: `Tour today: ${p.lancha}`, body: [p.hor.en, ...(p.embarque ? [`Boarding: ${p.embarque}`] : [])].join(" · ") }),
    es: p => ({ title: `Paseo hoy: ${p.lancha}`, body: [p.hor.es, ...(p.embarque ? [`Embarque: ${p.embarque}`] : [])].join(" · ") }),
  },
  // lembrete ao dono no app, ~2h antes do passeio da Búzios Lanchas (Rodrigo 2026-11-21: os donos às vezes esquecem)
  dono_inicio: {
    pt: p => ({ title: `Passeio hoje às ${p.hora}: ${p.lancha}`, body: [`Cliente: ${p.cliente || "-"}${p.tel ? " · WhatsApp " + p.tel : ""}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.resto ? [`Receber a bordo: ${p.resto}`] : [])].join(" · ") }),
    en: p => ({ title: `Tour today at ${p.hora}: ${p.lancha}`, body: [`Client: ${p.cliente || "-"}${p.tel ? " · WhatsApp " + p.tel : ""}`, ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), ...(p.resto ? [`Collect on board: ${p.resto}`] : [])].join(" · ") }),
    es: p => ({ title: `Paseo hoy a las ${p.hora}: ${p.lancha}`, body: [`Cliente: ${p.cliente || "-"}${p.tel ? " · WhatsApp " + p.tel : ""}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.resto ? [`Cobrar a bordo: ${p.resto}`] : [])].join(" · ") }),
  },
  cred_novo: {
    pt: p => ({ title: "Você tem um crédito", body: `${p.valor} para usar na ${p.lancha} até ${dataBR(p.ate)}. Toque para ver.` }),
    en: p => ({ title: "You have a credit", body: `${p.valor} to use on ${p.lancha} until ${dataBR(p.ate)}. Tap to see it.` }),
    es: p => ({ title: "Tienes un crédito", body: `${p.valor} para usar en ${p.lancha} hasta ${dataBR(p.ate)}. Toca para verlo.` }),
  },
  cred_removido: {
    pt: p => ({ title: "Crédito encerrado", body: `O seu crédito de ${p.valor} na ${p.lancha} foi encerrado.` }),
    en: p => ({ title: "Credit closed", body: `Your ${p.valor} credit on ${p.lancha} was closed.` }),
    es: p => ({ title: "Crédito cerrado", body: `Tu crédito de ${p.valor} en ${p.lancha} fue cerrado.` }),
  },
  // revenda da data (Rodrigo 21/12/2026): o sinal vira crédito enquanto a data está à venda; vendeu = crédito encerrado e estorno
  cred_revenda: {
    pt: p => ({ title: "Sua data está à venda", body: `Enquanto isso, ${p.valor} ficam como crédito na ${p.lancha}. Se vender, devolvemos o valor inteiro.` }),
    en: p => ({ title: "Your date is up for sale", body: `Meanwhile, ${p.valor} stays as credit on ${p.lancha}. If it sells, we refund the full amount.` }),
    es: p => ({ title: "Tu fecha está a la venta", body: `Mientras tanto, ${p.valor} quedan como crédito en la ${p.lancha}. Si se vende, te devolvemos el valor completo.` }),
  },
  cred_revendida: {
    pt: p => ({ title: "Sua data foi vendida", body: `O crédito de ${p.valor} na ${p.lancha} foi encerrado e o valor que você pagou está sendo devolvido.` }),
    en: p => ({ title: "Your date was sold", body: `Your ${p.valor} credit on ${p.lancha} was closed and the amount you paid is being refunded.` }),
    es: p => ({ title: "Tu fecha se vendió", body: `Tu crédito de ${p.valor} en la ${p.lancha} se cerró y te estamos devolviendo lo que pagaste.` }),
  },
  cred_revenda_fim: {
    pt: p => ({ title: "Sua data não foi vendida", body: `O crédito de ${p.valor} na ${p.lancha} continua valendo até ${dataBR(p.ate)}.` }),
    en: p => ({ title: "Your date was not sold", body: `Your ${p.valor} credit on ${p.lancha} stays valid until ${dataBR(p.ate)}.` }),
    es: p => ({ title: "Tu fecha no se vendió", body: `Tu crédito de ${p.valor} en la ${p.lancha} sigue valiendo hasta el ${dataBR(p.ate)}.` }),
  },
  cred_vence: {
    pt: p => ({ title: "Seu crédito vence em breve", body: `${p.valor} na ${p.lancha}, válido até ${dataBR(p.ate)}. Escolha a nova data e fale com a gente.` }),
    en: p => ({ title: "Your credit expires soon", body: `${p.valor} on ${p.lancha}, valid until ${dataBR(p.ate)}. Pick your new date and talk to us.` }),
    es: p => ({ title: "Tu crédito vence pronto", body: `${p.valor} en ${p.lancha}, válido hasta ${dataBR(p.ate)}. Elige la nueva fecha y habla con nosotros.` }),
  },
  cred_venceu: {
    pt: p => ({ title: "Crédito vencido", body: `O seu crédito de ${p.valor} na ${p.lancha} venceu em ${dataBR(p.ate)}.` }),
    en: p => ({ title: "Credit expired", body: `Your ${p.valor} credit on ${p.lancha} expired on ${dataBR(p.ate)}.` }),
    es: p => ({ title: "Crédito vencido", body: `Tu crédito de ${p.valor} en ${p.lancha} venció el ${dataBR(p.ate)}.` }),
  },
  cond_ok: {
    pt: p => ({ title: "Passeio de 4 horas confirmado", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.pt[p.horario] || p.horario}. O outro horário foi vendido. Toque para ver.` }),
    en: p => ({ title: "4-hour tour confirmed", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.en[p.horario] || p.horario}. The other time slot was sold. Tap to see.` }),
    es: p => ({ title: "Paseo de 4 horas confirmado", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.es[p.horario] || p.horario}. El otro horario se vendió. Toca para ver.` }),
  },
  cond_voltou: {
    pt: p => ({ title: "Seu passeio voltou para a diária", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.pt[p.horario] || p.horario}. Valor total R$ ${brl(p.valor)}. Toque para ver.` }),
    en: p => ({ title: "Your tour is back to the full day", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.en[p.horario] || p.horario}. Total R$ ${brl(p.valor)}. Tap to see.` }),
    es: p => ({ title: "Tu paseo volvió al día completo", body: `${p.lancha} · ${dataBR(p.data)} · ${SLOT.es[p.horario] || p.horario}. Total R$ ${brl(p.valor)}. Toca para ver.` }),
  },
  teste: {
    pt: () => ({ title: "Notificações ativadas", body: "Você vai receber os avisos da Búzios Lanchas aqui." }),
    en: () => ({ title: "Notifications are on", body: "You will get Búzios Lanchas alerts here." }),
    es: () => ({ title: "Notificaciones activadas", body: "Recibirás aquí los avisos de Búzios Lanchas." }),
  },
};


// aparelhos do app da Apple ficam em push_subs como "apns:<token>"; o envio vai direto para a Apple (APNs, chave .p8 nos segredos)
let apnsJwt: { t: string; em: number } | null = null;
async function apnsToken() {
  if (apnsJwt && Date.now() - apnsJwt.em < 50 * 60e3) return apnsJwt.t;
  const kid = Deno.env.get("APNS_KEY_ID")!, team = Deno.env.get("APNS_TEAM_ID")!;
  const pem = Deno.env.get("APNS_KEY_P8")!.replace(/-----[A-Z ]+-----/g, "").replace(/\s+/g, "");
  const key = await crypto.subtle.importKey("pkcs8", Uint8Array.from(atob(pem), c => c.charCodeAt(0)), { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const b64u = (b: Uint8Array) => btoa(String.fromCharCode(...b)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  const enc = (o: unknown) => b64u(new TextEncoder().encode(JSON.stringify(o)));
  const head = `${enc({ alg: "ES256", kid })}.${enc({ iss: team, iat: Math.floor(Date.now() / 1000) })}`;
  const sig = new Uint8Array(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(head)));
  apnsJwt = { t: `${head}.${b64u(sig)}`, em: Date.now() };
  return apnsJwt.t;
}
async function enviarApns(token: string, m: { title: string; body: string }, url: string, tag: string) {
  const r = await fetch(`https://api.push.apple.com/3/device/${token}`, {
    method: "POST",
    headers: { authorization: `bearer ${await apnsToken()}`, "apns-topic": "br.com.lanchaembuzios.app", "apns-push-type": "alert", "apns-priority": "10", "apns-collapse-id": tag.slice(0, 64) },
    body: JSON.stringify({ aps: { alert: { title: m.title, body: m.body }, sound: "default" }, url }),
  });
  if (!r.ok) throw Object.assign(new Error(await r.text()), { statusCode: r.status });
}

async function enviar(users: string[], tipo: string, p: any, url: string, so?: string) {
  if (!users.length) return 0;
  const k = await chaves();
  webpush.setVapidDetails("mailto:korvolive@gmail.com", k.publica, k.privada);
  let q = db.from("push_subs").select("endpoint, p256dh, auth, lang").in("user_id", users);
  if (so) q = q.eq("endpoint", so); // teste: só este aparelho
  const { data: subs } = await q;
  let n = 0;
  await Promise.all((subs || []).map(async s => {
    let m = (TXT[tipo][s.lang] || TXT[tipo].pt)(p);
    const qt = quemTxt(p.o, ["pt", "en", "es"].includes(s.lang) ? s.lang : "pt");
    if (qt) m = { ...m, body: `${m.body} · ${QUEM_ROT[["pt", "en", "es"].includes(s.lang) ? s.lang : "pt"]}: ${qt}` };
    try {
      if (s.endpoint.startsWith("apns:")) {
        await enviarApns(s.endpoint.slice(5), m, url, `${tipo}-${p.id ?? "t"}`);
        n++; console.log("push ok", tipo, "apns");
        return;
      }
      await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, JSON.stringify({ ...m, url, tag: `${tipo}-${p.id ?? "t"}` }), { TTL: 86400, urgency: "high" });
      n++;
      console.log("push ok", tipo, new URL(s.endpoint).host);
    } catch (e: any) {
      const host = s.endpoint.startsWith("apns:") ? "apns" : new URL(s.endpoint).host;
      console.error("push falhou", tipo, e?.statusCode, host, e?.body || String(e));
      if (e?.statusCode === 404 || e?.statusCode === 410 || (host === "apns" && /BadDeviceToken|Unregistered/.test(String(e?.message)))) await db.from("push_subs").delete().eq("endpoint", s.endpoint);
    }
  }));
  return n;
}

// cupom de fidelidade do passeio: vai junto do pedido de avaliação, no celular e no e-mail (Rodrigo 2026-10-23)
const CUP_TXT: Record<string, (c: any) => string> = {
  pt: c => `Avalie o marinheiro e ganhe um cupom de desconto ${c?.site ? "para o seu próximo passeio com a gente, em qualquer embarcação" : "para o seu próximo passeio nesta mesma lancha"}, válido por 6 meses.`,
  en: c => `Rate the skipper and get a discount coupon ${c?.site ? "for your next tour with us, on any boat" : "for your next tour on this same boat"}, valid for 6 months.`,
  es: c => `Califica al marinero y gana un cupón de descuento ${c?.site ? "para tu próximo paseo con nosotros, en cualquier embarcación" : "para tu próximo paseo en esta misma lancha"}, válido por 6 meses.`,
};
const CUP_USO: Record<string, string> = {
  pt: "O cupom aparece na sua conta assim que você avaliar o marinheiro. Para usar, na hora de reservar toque em Usar meu cupom.",
  en: "The coupon shows up in your account as soon as you rate the skipper. To use it, tap Use my coupon when booking.",
  es: "El cupón aparece en tu cuenta en cuanto califiques al marinero. Para usarlo, al reservar toca Usar mi cupón.",
};
async function cupomDo(bid: number, cli: string) {
  // cupom só nasce depois que o cliente avalia (Rodrigo 2026-10-23): aqui só promete o valor do cupom do dono da lancha
  const { data: p } = await db.from("pedidos").select("id, lancha, vendedor").eq("bloqueio_id", bid).eq("cliente", cli).eq("status", "aprovado").limit(1).maybeSingle();
  if (!p) return null;
  const { data: b } = await db.from("bloqueios").select("data").eq("id", bid).maybeSingle();
  if (!b || b.data < "2026-10-22") return null;
  if ((await db.from("avaliacoes").select("pedido_id").eq("pedido_id", p.id).maybeSingle()).data) return null; // já avaliou
  // cupom do dono, que vale na mesma lancha; lancha sem cupom do dono: cupom do site, em qualquer lancha (Rodrigo 2026-11-20)
  const { data: cd, error } = await db.from("cupom_dono").select("valor").eq("lancha", p.lancha).maybeSingle();
  if (!error && cd && Number(cd.valor) > 0) return { valor: `R$ ${cd.valor}` };
  const { data: cfg } = await db.from("cupom_site_config").select("aval_ativo, aval_desde").eq("id", 1).maybeSingle();
  if (cfg?.aval_ativo && b.data >= cfg.aval_desde) return { site: true };
  return null;
}

// e-mail pelo Supabase (modelo "Magic Link", SMTP da Brevo): com user_metadata.msg preenchido o modelo mostra esta mensagem,
// e o botão entra logado no app. Depois o msg sai de novo, para o "entrar por link" voltar a ser o e-mail normal.
const HOR: Record<string, Record<string, string>> = {
  pt: { manha: "Manhã (10h às 14h)", tarde: "Tarde (14h às 18h)", dia: "Dia inteiro (10h às 17h)", noite: "Noite" },
  en: { manha: "Morning (10am to 2pm)", tarde: "Afternoon (2pm to 6pm)", dia: "Full day (10am to 5pm)", noite: "Night" },
  es: { manha: "Mañana (10h a 14h)", tarde: "Tarde (14h a 18h)", dia: "Día completo (10h a 17h)", noite: "Noche" },
};
const hm = (x: string, lang: string) => { const [h, m] = x.split(":").map(Number); if (lang === "en") return (h % 12 || 12) + (m ? ":" + String(m).padStart(2, "0") : "") + (h < 12 ? "am" : "pm"); return h + "h" + (m ? String(m).padStart(2, "0") : ""); };
// reserva alterada: "Lancha · data · horário · pessoas · valor" (valor só quando mudou)
const brl = (v: any) => Number(v).toLocaleString("pt-BR");
// como o cliente paga o restante no embarque (Rodrigo 2026-12-07): chave "Aceito cartão no embarque" da lancha (p.cartao); diz só o que é aceito
const FORMA_RESTO: Record<string, [string, string]> = {
  pt: ["em Pix ou dinheiro em espécie", "em Pix, dinheiro ou cartão"],
  en: ["by Pix or in cash (please bring Brazilian reais)", "by Pix, cash or card"],
  es: ["por Pix o en efectivo (trae reales en efectivo)", "por Pix, en efectivo o con tarjeta"],
};
const fr = (l: string, p: any) => (FORMA_RESTO[l] || FORMA_RESTO.pt)[p?.cartao ? 1 : 0];
const cartaoEmb = async (slug: string) => !!(await db.from("lanchas").select("cartao_embarque").eq("slug", slug).maybeSingle()).data?.cartao_embarque;
const PES: Record<string, string> = { pt: "pessoas", en: "people", es: "personas" };
const resumo = (x: any, lang: string) => [x.nome, dataBR(x.data), horario({ horario: x.horario }, x, lang), ...(x.pessoas ? [`${x.pessoas} ${PES[lang]}`] : []), ...(x.mostraValor && +x.valor > 0 ? [`R$ ${brl(x.valor)}`] : [])].join(" · ");
const horario = (b: any, a: any, lang: string) => a?.hora_ini && a?.hora_fim
  ? `${(HOR[lang][b.horario] || b.horario).replace(/ \(.*$/, "")} (${hm(a.hora_ini, lang)} ${{ pt: "às", en: "to", es: "a" }[lang]} ${hm(a.hora_fim, lang)})`
  : HOR[lang][b.horario] || b.horario;
// localização dos locais de embarque fixos (pins do Rodrigo); vai só para o cliente, dono e marinheiro já conhecem os lugares
const MAPA: Record<string, string> = {
  "Píer do Golfinho (Praia dos Ossos)": "https://maps.app.goo.gl/Qe2YacVDVvZcgYbN9",
  "Porto Veleiro (Praia dos Ossos)": "https://maps.app.goo.gl/3YanCFbVSmcZjGdCA",
  "BR Marina": "https://maps.app.goo.gl/2cNUHqhBYXmWD8By9",
  "Píer do Centro": "https://maps.app.goo.gl/ZBat1GF7X6DfnJ9W7",
  "Píer Porto da Barra": "https://maps.app.goo.gl/EEHSdyrpAcoogHULA",
  "Azul Marina": "https://maps.app.goo.gl/92BjzPAprjhsMJxm6",
  "Cais dos Pescadores (Praia da Armação)": "https://www.google.com/maps/place/Cais+dos+Pescadores+-+Praia+da+Arma%C3%A7%C3%A3o/@-22.7492249,-41.8818401,18z/data=!4m6!3m5!1s0x96550985910565:0xe2e2496ebbb150b7!8m2!3d-22.7492249!4d-41.8818401!16s%2Fg%2F11c1nz97th", // 28/12/2026 Rodrigo
  "Marine Canal Búzios": "https://www.google.com/maps/place/Marine+Canal+B%C3%BAzios/@-22.7499168,-41.9606266,17z/data=!4m6!3m5!1s0x97014852c4a345:0x68b3527f45f989ff!8m2!3d-22.7499168!4d-41.9606266!16s%2Fg%2F11y3lw027g",
};
// taxa de embarque dos pîres particulares, paga pelo cliente direto no local (BR Marina, Azul Marina, Marine Canal Búzios, Cais dos Pescadores, Píer do Centro e Píer Porto da Barra não cobram)
const TAXA: Record<string, [string, number]> = { "Porto Veleiro (Praia dos Ossos)": ["Porto Veleiro", 10], "Píer do Golfinho (Praia dos Ossos)": ["Píer do Golfinho", 5] };
const TAXA_TXT: Record<string, (l: string, v: number) => string> = {
  pt: (l, v) => `Por ser um píer privativo, o ${l} cobra uma pequena taxa de embarque de R$ ${v} por pessoa, paga direto no local.`,
  en: (l, v) => `Because it is a private pier, ${l} charges a small boarding fee of R$ ${v} per person, paid directly there.`,
  es: (l, v) => `Por ser un muelle privado, ${l} cobra una pequeña tasa de embarque de R$ ${v} por persona, que se paga directamente allí.`,
};
const taxa = (e: string, lang: string) => TAXA[e] ? (TAXA_TXT[lang] || TAXA_TXT.pt)(TAXA[e][0], TAXA[e][1]) : "";
const MAIL: Record<string, Record<string, (p: any) => any>> = {
  foto_novo: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: "A Búzios Lanchas cadastrou você como fotógrafo. Para o seu perfil aparecer para os clientes na página das lanchas, complete no app:", linhas: ["Foto de perfil (do seu rosto, para o cliente saber quem vai a bordo)", "Sua diária (R$ 300 a R$ 800): você recebe ela inteira", "O pacote: quantas fotos tratadas o cliente escolhe, vídeos, drone e prazo de entrega (24, 48 ou 72 h)", "Pelo menos 2 exemplos do seu trabalho (fotos ou vídeos)", "Seu WhatsApp e a conta para receber"], nota: "Depois de preenchido, a Búzios Lanchas confere e libera o seu perfil no site.", botao: "Completar meu perfil" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: "Búzios Lanchas registered you as a photographer. For your profile to show to clients on the boat pages, complete it in the app:", linhas: ["Profile photo (your face, so clients know who is coming on board)", "Your daily rate (R$ 300 to R$ 800): you get all of it", "The package: how many retouched photos the client picks, videos, drone and delivery time (24, 48 or 72 h)", "At least 2 samples of your work (photos or videos)", "Your WhatsApp and the account to get paid"], nota: "Once it's filled in, Búzios Lanchas checks it and publishes your profile on the site.", botao: "Complete my profile" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: "Búzios Lanchas te registró como fotógrafo. Para que tu perfil aparezca a los clientes en la página de las lanchas, complétalo en la app:", linhas: ["Foto de perfil (de tu rostro, para que el cliente sepa quién sube a bordo)", "Tu tarifa diaria (R$ 300 a R$ 800): la recibes completa", "El paquete: cuántas fotos tratadas elige el cliente, videos, dron y plazo de entrega (24, 48 o 72 h)", "Al menos 2 ejemplos de tu trabajo (fotos o videos)", "Tu WhatsApp y la cuenta para cobrar"], nota: "Cuando lo completes, Búzios Lanchas lo revisa y publica tu perfil en el sitio.", botao: "Completar mi perfil" }),
  },
  dono: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `A Búzios Lanchas confirmou um passeio novo na ${p.lancha}.`, linhas: [`Data: ${p.data}`, `Horário: ${p.horario}`, ...(p.pessoas ? [`Pessoas: ${p.pessoas}`] : []), ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}`] : [])], nota: p.semMar ? "Abra a agenda e escolha quem vai pilotar." : "O passeio já está na sua agenda.", botao: "Abrir minha agenda" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `Búzios Lanchas confirmed a new trip on ${p.lancha}.`, linhas: [`Date: ${p.data}`, `Time: ${p.horario}`, ...(p.pessoas ? [`People: ${p.pessoas}`] : []), ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), ...(p.cliente ? [`Client: ${p.cliente}`] : [])], nota: p.semMar ? "Open the schedule and choose who will drive." : "The trip is already in your schedule.", botao: "Open my schedule" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Búzios Lanchas confirmó un paseo nuevo en ${p.lancha}.`, linhas: [`Fecha: ${p.data}`, `Horario: ${p.horario}`, ...(p.pessoas ? [`Personas: ${p.pessoas}`] : []), ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}`] : [])], nota: p.semMar ? "Abre la agenda y elige quién va a pilotar." : "El paseo ya está en tu agenda.", botao: "Abrir mi agenda" }),
  },
  pedido: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `Pedido novo de reserva pelo site: ${p.lancha}.`, linhas: [...quemLinha(p, "pt"), `Cliente: ${p.cliente}`, ...(p.whats ? [`WhatsApp: ${p.whats}`] : []), `Data: ${p.data}`, `Horário: ${p.horario}`, `Pessoas: ${p.pessoas}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : [])], nota: "O pedido está em Reservas › Pendentes. Se a lancha estiver livre, toque em Liberar pagamento; quando o sinal chegar, toque em Aprovar.", botao: "Abrir as reservas" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `New booking request from the website: ${p.lancha}.`, linhas: [...quemLinha(p, "en"), `Client: ${p.cliente}`, ...(p.whats ? [`WhatsApp: ${p.whats}`] : []), `Date: ${p.data}`, `Time: ${p.horario}`, `People: ${p.pessoas}`, ...(p.embarque ? [`Boarding: ${p.embarque}`] : [])], nota: "The request is in Bookings › Pending. If the boat is free, tap Release payment; when the deposit arrives, tap Approve.", botao: "Open bookings" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Pedido nuevo de reserva desde el sitio: ${p.lancha}.`, linhas: [...quemLinha(p, "es"), `Cliente: ${p.cliente}`, ...(p.whats ? [`WhatsApp: ${p.whats}`] : []), `Fecha: ${p.data}`, `Horario: ${p.horario}`, `Personas: ${p.pessoas}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : [])], nota: "El pedido está en Reservas › Pendientes. Si la lancha está libre, toca Liberar pago; cuando llegue la seña, toca Aprobar.", botao: "Abrir las reservas" }),
  },
  op_pedido: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: p.quem ? `O vendedor ${p.quem} lançou um pedido de reserva: ${p.lancha}.` : `O Lucas lançou um pedido de reserva: ${p.lancha}.`, linhas: [...quemLinha(p, "pt"), `Cliente: ${p.cliente}`, `Data: ${p.data}`, `Horário: ${p.horario}`, `Pessoas: ${p.pessoas}`, ...(p.valor ? [`Valor combinado: ${p.valor}`] : []), ...(p.com ? [`Comissão do vendedor: ${p.com}`] : []), ...(p.sinal ? [`Sinal combinado: ${p.sinal}`] : [])], nota: "O pedido está em Reservas › Consultas. Toque em Aprovar como está.", botao: "Abrir as reservas" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: p.quem ? `The seller ${p.quem} launched a booking request: ${p.lancha}.` : `Lucas launched a booking request: ${p.lancha}.`, linhas: [...quemLinha(p, "en"), `Client: ${p.cliente}`, `Date: ${p.data}`, `Time: ${p.horario}`, `People: ${p.pessoas}`, ...(p.valor ? [`Agreed price: ${p.valor}`] : []), ...(p.com ? [`Seller commission: ${p.com}`] : []), ...(p.sinal ? [`Agreed deposit: ${p.sinal}`] : [])], nota: "The request is in Bookings › Inquiries. Tap Approve as is.", botao: "Open bookings" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: p.quem ? `El vendedor ${p.quem} cargó un pedido de reserva: ${p.lancha}.` : `Lucas cargó un pedido de reserva: ${p.lancha}.`, linhas: [...quemLinha(p, "es"), `Cliente: ${p.cliente}`, `Fecha: ${p.data}`, `Horario: ${p.horario}`, `Personas: ${p.pessoas}`, ...(p.valor ? [`Valor acordado: ${p.valor}`] : []), ...(p.com ? [`Comisión del vendedor: ${p.com}`] : []), ...(p.sinal ? [`Seña acordada: ${p.sinal}`] : [])], nota: "El pedido está en Reservas › Consultas. Toca Aprobar tal cual.", botao: "Abrir las reservas" }),
  },
  op_pre: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `O Lucas criou uma pré-reserva: ${p.lancha}.`, linhas: [...quemLinha(p, "pt"), `Cliente: ${p.cliente}`, `Data: ${p.data}`, `Horário: ${p.horario}`, `Pessoas: ${p.pessoas}`, ...(p.valor ? [`Valor: ${p.valor}`] : []), ...(p.sinal ? [`Sinal combinado: ${p.sinal}`] : [])], nota: "A data já está segura esperando o sinal. Quando o Pix entrar, abra Reservas › Sinais pendentes e toque em Cliente pagou.", botao: "Abrir as reservas" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `Lucas created a pre-booking: ${p.lancha}.`, linhas: [...quemLinha(p, "en"), `Client: ${p.cliente}`, `Date: ${p.data}`, `Time: ${p.horario}`, `People: ${p.pessoas}`, ...(p.valor ? [`Price: ${p.valor}`] : []), ...(p.sinal ? [`Agreed deposit: ${p.sinal}`] : [])], nota: "The date is already held waiting for the deposit. When the Pix comes in, open Bookings › Pending deposits and tap Client paid.", botao: "Open bookings" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Lucas creó una pre-reserva: ${p.lancha}.`, linhas: [...quemLinha(p, "es"), `Cliente: ${p.cliente}`, `Fecha: ${p.data}`, `Horario: ${p.horario}`, `Personas: ${p.pessoas}`, ...(p.valor ? [`Valor: ${p.valor}`] : []), ...(p.sinal ? [`Seña acordada: ${p.sinal}`] : [])], nota: "La fecha ya está guardada esperando la seña. Cuando entre el Pix, abre Reservas › Señas pendientes y toca El cliente pagó.", botao: "Abrir las reservas" }),
  },
  op_comprovante: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `O Lucas anexou o comprovante do sinal de ${p.cliente || "um cliente"}: ${p.lancha}.`, linhas: [...quemLinha(p, "pt"), `Data: ${p.data}`, `Horário: ${p.horario}`], nota: "A data fica segura até você conferir. Confira o Pix no banco, abra o passeio e preencha o sinal.", botao: "Abrir os passeios" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `Lucas attached ${p.cliente || "a client"}'s deposit receipt: ${p.lancha}.`, linhas: [...quemLinha(p, "en"), `Date: ${p.data}`, `Time: ${p.horario}`], nota: "The date stays held until you check it. Check the Pix in the bank, open the tour and enter the deposit.", botao: "Open tours" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Lucas adjuntó el comprobante de la seña de ${p.cliente || "un cliente"}: ${p.lancha}.`, linhas: [...quemLinha(p, "es"), `Fecha: ${p.data}`, `Horario: ${p.horario}`], nota: "La fecha queda reservada hasta que la revises. Revisa el Pix en el banco, abre el paseo y carga la seña.", botao: "Abrir los paseos" }),
  },
  op_alteracao: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `O Lucas pediu uma alteração na reserva de ${p.cliente || "um cliente"}: ${p.lancha}.`, linhas: [...quemLinha(p, "pt"), `Data: ${p.data}`, `Horário: ${p.horario}`, ...(p.motivo ? [`Motivo: ${p.motivo}`] : [])], nota: "A alteração está no topo de Reservas. Toque em Aprovar ou Recusar.", botao: "Abrir as reservas" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `Lucas asked to change ${p.cliente || "a client"}'s booking: ${p.lancha}.`, linhas: [...quemLinha(p, "en"), `Date: ${p.data}`, `Time: ${p.horario}`, ...(p.motivo ? [`Reason: ${p.motivo}`] : [])], nota: "The change is at the top of Bookings. Tap Approve or Refuse.", botao: "Open bookings" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Lucas pidió un cambio en la reserva de ${p.cliente || "un cliente"}: ${p.lancha}.`, linhas: [...quemLinha(p, "es"), `Fecha: ${p.data}`, `Horario: ${p.horario}`, ...(p.motivo ? [`Motivo: ${p.motivo}`] : [])], nota: "El cambio está arriba en Reservas. Toca Aprobar o Rechazar.", botao: "Abrir las reservas" }),
  },
  mar: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `Você foi escolhido para pilotar a ${p.lancha}.`, linhas: [`Data: ${p.data}`, `Horário: ${p.horario}`, ...(p.pessoas ? [`Pessoas: ${p.pessoas}`] : []), ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...p.donos.map((d: any) => `Dono da lancha: ${d}`)], nota: p.ehDono ? "Se não puder ir, fale direto com a Búzios Lanchas." : "Se não puder ir, avise pelo app em \"Não vou poder ir\".", botao: "Ver meus passeios" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `You were chosen to drive ${p.lancha}.`, linhas: [`Date: ${p.data}`, `Time: ${p.horario}`, ...(p.pessoas ? [`People: ${p.pessoas}`] : []), ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), ...(p.cliente ? [`Client: ${p.cliente}`] : []), ...p.donos.map((d: any) => `Boat owner: ${d}`)], nota: p.ehDono ? "If you can't make it, talk to Búzios Lanchas directly." : "If you can't make it, tell us in the app with \"I can't make it\".", botao: "See my trips" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Te eligieron para pilotar ${p.lancha}.`, linhas: [`Fecha: ${p.data}`, `Horario: ${p.horario}`, ...(p.pessoas ? [`Personas: ${p.pessoas}`] : []), ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...p.donos.map((d: any) => `Dueño de la lancha: ${d}`)], nota: p.ehDono ? "Si no puedes ir, habla directamente con Búzios Lanchas." : "Si no puedes ir, avisa en la app con \"No voy a poder ir\".", botao: "Ver mis paseos" }),
  },
  ajud: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `Você foi escalado como ajudante na ${p.lancha}.`, linhas: [`Data: ${p.data}`, `Horário: ${p.horario}`, ...(p.pessoas ? [`Pessoas: ${p.pessoas}`] : []), ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.marinheiro ? [`Marinheiro: ${p.marinheiro}`] : [])], nota: "Os seus passeios ficam no app, em Minha agenda.", botao: "Ver meus passeios" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `You were assigned as deckhand on ${p.lancha}.`, linhas: [`Date: ${p.data}`, `Time: ${p.horario}`, ...(p.pessoas ? [`People: ${p.pessoas}`] : []), ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), ...(p.marinheiro ? [`Skipper: ${p.marinheiro}`] : [])], nota: "Your trips are in the app, under My schedule.", botao: "See my trips" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Te asignaron como ayudante en ${p.lancha}.`, linhas: [`Fecha: ${p.data}`, `Horario: ${p.horario}`, ...(p.pessoas ? [`Personas: ${p.pessoas}`] : []), ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.marinheiro ? [`Marinero: ${p.marinheiro}`] : [])], nota: "Tus paseos están en la app, en Mi agenda.", botao: "Ver mis paseos" }),
  },
  mar_lista: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: "Estes passeios estão na sua agenda. Guarde os horários:", linhas: [...p.itens.map((i: any) => [`${ROT_MAR.pt[i.t]}: ${i.lancha}`, i.data, i.hor.pt, ...(i.embarque ? [`Embarque: ${i.embarque}`] : []), ...(i.pessoas ? [`${i.pessoas} pessoas`] : []), ...(i.cliente ? [`Cliente: ${i.cliente}`] : [])].join(" · ")), ...p.donos.map((d: any) => `Dono da lancha: ${d}`)], nota: "Se não puder ir a algum, avise o dono da lancha na hora.", botao: "Abrir o app" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: "These tours are on your schedule. Note the times:", linhas: [...p.itens.map((i: any) => [`${ROT_MAR.en[i.t]}: ${i.lancha}`, i.data, i.hor.en, ...(i.embarque ? [`Boarding: ${i.embarque}`] : []), ...(i.pessoas ? [`${i.pessoas} people`] : []), ...(i.cliente ? [`Client: ${i.cliente}`] : [])].join(" · ")), ...p.donos.map((d: any) => `Boat owner: ${d}`)], nota: "If you can't make one, tell the boat owner right away.", botao: "Open the app" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: "Estos paseos están en tu agenda. Anota los horarios:", linhas: [...p.itens.map((i: any) => [`${ROT_MAR.es[i.t]}: ${i.lancha}`, i.data, i.hor.es, ...(i.embarque ? [`Embarque: ${i.embarque}`] : []), ...(i.pessoas ? [`${i.pessoas} personas`] : []), ...(i.cliente ? [`Cliente: ${i.cliente}`] : [])].join(" · ")), ...p.donos.map((d: any) => `Dueño de la lancha: ${d}`)], nota: "Si no puedes ir a alguno, avisa al dueño de la lancha enseguida.", botao: "Abrir la app" }),
  },
  merc_conf: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `Um cliente da Búzios Lanchas fez um pedido para o passeio na lancha ${p.lancha}. Chegue ao local de embarque pelo menos 15 minutos antes do horário do passeio e entregue ao cliente (não chegue em cima da hora: atrasa o passeio; o marinheiro não desce). Combine o encontro com o cliente pelo WhatsApp e marque "entregue" no app:`, linhas: [`Data: ${p.data}`, `Entregar ao cliente até: ${p.ate}`, `Passeio: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.mapa ? [`Mapa: ${p.mapa}`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}${p.tel ? " · " + p.tel : ""}`] : []), ...(p.mar ? [`Marinheiro: ${p.mar}`] : []), `Itens do pedido (${p.lista.length}):`, ...p.lista.map((x: string) => `• ${x}`), `Você recebe: ${p.neto}`] }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `A Búzios Lanchas client placed an order for the tour on ${p.lancha}. Be at the boarding point at least 15 minutes before the tour time and hand it to the client (never at the last minute: it delays the tour). Arrange the meeting with the client on WhatsApp and mark it "delivered" in the app:`, linhas: [`Date: ${p.data}`, `Deliver to the client by: ${p.ate}`, `Tour: ${p.horario}`, ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), ...(p.mapa ? [`Map: ${p.mapa}`] : []), ...(p.cliente ? [`Client: ${p.cliente}${p.tel ? " · " + p.tel : ""}`] : []), ...(p.mar ? [`Skipper: ${p.mar}`] : []), `Order items (${p.lista.length}):`, ...p.lista.map((x: string) => `• ${x}`), `You receive: ${p.neto}`] }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Un cliente de Búzios Lanchas hizo un pedido para el paseo en la lancha ${p.lancha}. Llega al lugar de embarque al menos 15 minutos antes del horario del paseo y entrégalo al cliente (nunca justo a la hora: atrasa el paseo). Combina el encuentro con el cliente por WhatsApp y marca "entregado" en la app:`, linhas: [`Fecha: ${p.data}`, `Entregar al cliente hasta: ${p.ate}`, `Paseo: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.mapa ? [`Mapa: ${p.mapa}`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}${p.tel ? " · " + p.tel : ""}`] : []), ...(p.mar ? [`Marinero: ${p.mar}`] : []), `Ítems del pedido (${p.lista.length}):`, ...p.lista.map((x: string) => `• ${x}`), `Recibes: ${p.neto}`] }),
  },
  merc_alt: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `A entrega na lancha ${p.lancha} mudou. Veja como ficou:`, linhas: [`Data: ${p.data}`, `Entregar ao cliente até: ${p.ate}`, `Passeio: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.mapa ? [`Mapa: ${p.mapa}`] : []), `Itens do pedido (${p.lista.length}):`, ...p.lista.map((x: string) => `• ${x}`)] }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `The delivery to the boat ${p.lancha} changed. Here is how it is now:`, linhas: [`Date: ${p.data}`, `Deliver to the client by: ${p.ate}`, `Tour: ${p.horario}`, ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), ...(p.mapa ? [`Map: ${p.mapa}`] : []), `Order items (${p.lista.length}):`, ...p.lista.map((x: string) => `• ${x}`)] }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `La entrega en la lancha ${p.lancha} cambió. Así quedó:`, linhas: [`Fecha: ${p.data}`, `Entregar al cliente hasta: ${p.ate}`, `Paseo: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.mapa ? [`Mapa: ${p.mapa}`] : []), `Ítems del pedido (${p.lista.length}):`, ...p.lista.map((x: string) => `• ${x}`)] }),
  },
  merc_vespera: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `Lembrete: amanhã tem entrega de bebidas na lancha ${p.lancha}.`, linhas: [`Data: ${p.data}`, `Entregar ao cliente até: ${p.ate}`, `Passeio: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.mapa ? [`Mapa: ${p.mapa}`] : []), ...(p.mar ? [`Marinheiro: ${p.mar}`] : []), `Itens do pedido (${p.lista.length}):`, ...p.lista.map((x: string) => `• ${x}`)] }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `Reminder: tomorrow there is a drinks delivery to the boat ${p.lancha}.`, linhas: [`Date: ${p.data}`, `Deliver to the client by: ${p.ate}`, `Tour: ${p.horario}`, ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), ...(p.mapa ? [`Map: ${p.mapa}`] : []), ...(p.mar ? [`Skipper: ${p.mar}`] : []), `Order items (${p.lista.length}):`, ...p.lista.map((x: string) => `• ${x}`)] }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Recordatorio: mañana hay entrega de bebidas en la lancha ${p.lancha}.`, linhas: [`Fecha: ${p.data}`, `Entregar al cliente hasta: ${p.ate}`, `Paseo: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.mapa ? [`Mapa: ${p.mapa}`] : []), ...(p.mar ? [`Marinero: ${p.mar}`] : []), `Ítems del pedido (${p.lista.length}):`, ...p.lista.map((x: string) => `• ${x}`)] }),
  },
  merc_cli: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `Seu pedido no ${p.merc} para o passeio na ${p.lancha} será entregue a você no local de embarque. Chegue 15 minutos antes do horário do passeio para receber (o marinheiro te aguarda na lancha; chegar em cima da hora atrasa o passeio) e combine o encontro com eles pelo WhatsApp:`, linhas: [`Mercado: ${p.merc}`, ...(p.wa ? [`WhatsApp: ${p.wa}`] : []), `Data: ${p.data}`, `Seu pedido (${p.lista.length} itens):`, ...p.lista.map((x: string) => `• ${x}`)] }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `Your order with ${p.merc} for your tour on ${p.lancha} will be handed to you at the boarding point. Arrive 15 minutes before the tour time to receive it (the skipper waits for you on the boat; arriving late delays your tour) and arrange the meeting with them on WhatsApp:`, linhas: [`Store: ${p.merc}`, ...(p.wa ? [`WhatsApp: ${p.wa}`] : []), `Date: ${p.data}`, `Your order (${p.lista.length} items):`, ...p.lista.map((x: string) => `• ${x}`)] }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Tu pedido en ${p.merc} para el paseo en ${p.lancha} se te entrega en el lugar de embarque. Llega 15 minutos antes del horario del paseo para recibirlo (el marinero te espera en la lancha; llegar tarde atrasa tu paseo) y combina el encuentro con ellos por WhatsApp:`, linhas: [`Mercado: ${p.merc}`, ...(p.wa ? [`WhatsApp: ${p.wa}`] : []), `Fecha: ${p.data}`, `Tu pedido (${p.lista.length} ítems):`, ...p.lista.map((x: string) => `• ${x}`)] }),
  },
  bar_conf: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `A sua empresa tem um passeio com barman confirmado pela Búzios Lanchas, na ${p.lancha} (diária completa). Mande um barman da sua equipe: ele embarca e desembarca junto com o grupo e ocupa um lugar na lancha:`, linhas: [`Data: ${p.data}`, `Horário: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.mapa ? [`Mapa: ${p.mapa}`] : []), ...(p.pessoas ? [`Pessoas: ${p.pessoas}`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...(p.tel ? [`WhatsApp do cliente: ${p.tel}`] : []), p.itens ? `Levar: ${p.itens}` : "Só o serviço: o cliente leva as bebidas", ...(p.falta ? ["Falta escolher no app quem da equipe vai"] : [])], nota: "O cliente também recebeu o contato da empresa. Escolha no app quem da equipe vai. Os seus passeios ficam no app.", botao: "Ver meus passeios" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `Your company has a tour with a bartender confirmed by Búzios Lanchas, on ${p.lancha} (full day). Send a bartender from your team: they board and get off with the group and take one seat on the boat:`, linhas: [`Date: ${p.data}`, `Time: ${p.horario}`, ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), ...(p.mapa ? [`Map: ${p.mapa}`] : []), ...(p.pessoas ? [`People: ${p.pessoas}`] : []), ...(p.cliente ? [`Client: ${p.cliente}`] : []), ...(p.tel ? [`Client's WhatsApp: ${p.tel}`] : []), p.itens ? `Bring: ${p.itens}` : "Service only: the client brings the drinks", ...(p.falta ? ["Choose in the app who from your team goes"] : [])], nota: "The client also got the company contact. Choose in the app who from your team goes. Your tours are in the app.", botao: "See my tours" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Tu empresa tiene un paseo con barman confirmado por Búzios Lanchas, en ${p.lancha} (día completo). Manda un barman de tu equipo: embarca y desembarca con el grupo y ocupa un lugar en la lancha:`, linhas: [`Fecha: ${p.data}`, `Horario: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.mapa ? [`Mapa: ${p.mapa}`] : []), ...(p.pessoas ? [`Personas: ${p.pessoas}`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...(p.tel ? [`WhatsApp del cliente: ${p.tel}`] : []), p.itens ? `Llevar: ${p.itens}` : "Solo el servicio: el cliente lleva las bebidas", ...(p.falta ? ["Falta elegir en la app quién del equipo va"] : [])], nota: "El cliente también recibió el contacto de la empresa. Elige en la app quién del equipo va. Tus paseos están en la app.", botao: "Ver mis paseos" }),
  },
  bar_alt: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `O passeio da ${p.lancha} com barman da sua empresa mudou. Veja como ficou:`, linhas: [`Data: ${p.data}`, `Horário: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.mapa ? [`Mapa: ${p.mapa}`] : []), ...(p.pessoas ? [`Pessoas: ${p.pessoas}`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...(p.tel ? [`WhatsApp do cliente: ${p.tel}`] : []), p.itens ? `Levar: ${p.itens}` : "Só o serviço: o cliente leva as bebidas", ...(p.falta ? ["Falta escolher no app quem da equipe vai"] : [])], nota: "Se não puder atender, fale com a Búzios Lanchas na hora.", botao: "Ver meus passeios" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `The ${p.lancha} tour with your company's bartender changed. Here is how it is now:`, linhas: [`Date: ${p.data}`, `Time: ${p.horario}`, ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), ...(p.mapa ? [`Map: ${p.mapa}`] : []), ...(p.pessoas ? [`People: ${p.pessoas}`] : []), ...(p.cliente ? [`Client: ${p.cliente}`] : []), ...(p.tel ? [`Client's WhatsApp: ${p.tel}`] : []), p.itens ? `Bring: ${p.itens}` : "Service only: the client brings the drinks", ...(p.falta ? ["Choose in the app who from your team goes"] : [])], nota: "If you can't make it, tell Búzios Lanchas right away.", botao: "See my tours" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `El paseo de ${p.lancha} con barman de tu empresa cambió. Así quedó:`, linhas: [`Fecha: ${p.data}`, `Horario: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.mapa ? [`Mapa: ${p.mapa}`] : []), ...(p.pessoas ? [`Personas: ${p.pessoas}`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...(p.tel ? [`WhatsApp del cliente: ${p.tel}`] : []), p.itens ? `Llevar: ${p.itens}` : "Solo el servicio: el cliente lleva las bebidas", ...(p.falta ? ["Falta elegir en la app quién del equipo va"] : [])], nota: "Si no puedes atender, avisa a Búzios Lanchas enseguida.", botao: "Ver mis paseos" }),
  },
  bar_vespera: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `Lembrete: amanhã a sua empresa tem barman no passeio da ${p.lancha}.`, linhas: [`Data: ${p.data}`, `Horário: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.mapa ? [`Mapa: ${p.mapa}`] : []), ...(p.pessoas ? [`Pessoas: ${p.pessoas}`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...(p.tel ? [`WhatsApp do cliente: ${p.tel}`] : []), p.itens ? `Levar: ${p.itens}` : "Só o serviço: o cliente leva as bebidas", ...(p.falta ? ["Falta escolher no app quem da equipe vai"] : [])], nota: "O barman deve chegar uns minutos antes do horário.", botao: "Ver meus passeios" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `Reminder: tomorrow your company has a bartender on the ${p.lancha} tour.`, linhas: [`Date: ${p.data}`, `Time: ${p.horario}`, ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), ...(p.mapa ? [`Map: ${p.mapa}`] : []), ...(p.pessoas ? [`People: ${p.pessoas}`] : []), ...(p.cliente ? [`Client: ${p.cliente}`] : []), ...(p.tel ? [`Client's WhatsApp: ${p.tel}`] : []), p.itens ? `Bring: ${p.itens}` : "Service only: the client brings the drinks", ...(p.falta ? ["Choose in the app who from your team goes"] : [])], nota: "The bartender should arrive a few minutes early.", botao: "See my tours" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Recordatorio: mañana tu empresa tiene barman en el paseo de ${p.lancha}.`, linhas: [`Fecha: ${p.data}`, `Horario: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.mapa ? [`Mapa: ${p.mapa}`] : []), ...(p.pessoas ? [`Personas: ${p.pessoas}`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...(p.tel ? [`WhatsApp del cliente: ${p.tel}`] : []), p.itens ? `Llevar: ${p.itens}` : "Solo el servicio: el cliente lleva las bebidas", ...(p.falta ? ["Falta elegir en la app quién del equipo va"] : [])], nota: "El barman debe llegar unos minutos antes.", botao: "Ver mis paseos" }),
  },
  bar_cli: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `Você contratou o barman da empresa ${p.bar} para o seu passeio na ${p.lancha}. A empresa manda um barman, que embarca e desembarca junto com vocês:`, linhas: [`Empresa: ${p.bar}`, ...(p.wa ? [`WhatsApp da empresa: ${p.wa}`] : []), ...(p.ig ? [`Instagram: @${p.ig}`] : []), `Data: ${p.data}`, `Horário: ${p.horario}`, p.itens ? `Itens: ${p.itens}` : "Nenhuma bebida incluída: levem as bebidas que quiserem"], nota: "O barman ocupa um lugar na lancha.", botao: "Ver minha reserva" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `You hired the bartender from ${p.bar} for your tour on ${p.lancha}. The company sends a bartender, who boards and gets off with you:`, linhas: [`Company: ${p.bar}`, ...(p.wa ? [`Company WhatsApp: ${p.wa}`] : []), ...(p.ig ? [`Instagram: @${p.ig}`] : []), `Date: ${p.data}`, `Time: ${p.horario}`, p.itens ? `Items: ${p.itens}` : "No drinks included: bring the drinks you want"], nota: "The bartender takes one seat on the boat.", botao: "See my booking" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Contrataste el barman de la empresa ${p.bar} para tu paseo en ${p.lancha}. La empresa manda un barman, que embarca y desembarca con ustedes:`, linhas: [`Empresa: ${p.bar}`, ...(p.wa ? [`WhatsApp de la empresa: ${p.wa}`] : []), ...(p.ig ? [`Instagram: @${p.ig}`] : []), `Fecha: ${p.data}`, `Horario: ${p.horario}`, p.itens ? `Ítems: ${p.itens}` : "Ninguna bebida incluida: lleven las bebidas que quieran"], nota: "El barman ocupa un lugar en la lancha.", botao: "Ver mi reserva" }),
  },
  foto_conf: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: p.emp ? `A sua empresa tem um passeio confirmado pela Búzios Lanchas, na ${p.lancha}. Mande um fotógrafo da sua equipe: ele embarca e desembarca junto com o grupo, no mesmo local:` : `Você tem um passeio confirmado pela Búzios Lanchas como fotógrafo, na ${p.lancha}. Você embarca e desembarca junto com o grupo, no mesmo local:`, linhas: [`Data: ${p.data}`, `Horário: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.mapa ? [`Mapa: ${p.mapa}`] : []), ...(p.pessoas ? [`Pessoas: ${p.pessoas} + você`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...(p.tel ? [`WhatsApp do cliente: ${p.tel}`] : []), ...usoF(p, "pt")], nota: "O cliente também recebeu o seu contato. Chegue uns minutos antes do horário. Os seus passeios ficam no app.", botao: "Ver meus passeios" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: p.emp ? `Your company has a tour confirmed by Búzios Lanchas, on ${p.lancha}. Send a photographer from your team: they board and get off with the group, at the same place:` : `You have a tour confirmed by Búzios Lanchas as photographer, on ${p.lancha}. You board and get off with the group, at the same place:`, linhas: [`Date: ${p.data}`, `Time: ${p.horario}`, ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), ...(p.mapa ? [`Map: ${p.mapa}`] : []), ...(p.pessoas ? [`People: ${p.pessoas} + you`] : []), ...(p.cliente ? [`Client: ${p.cliente}`] : []), ...(p.tel ? [`Client's WhatsApp: ${p.tel}`] : []), ...usoF(p, "en")], nota: "The client also got your contact. Arrive a few minutes early. Your tours are in the app.", botao: "See my tours" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: p.emp ? `Tu empresa tiene un paseo confirmado por Búzios Lanchas, en ${p.lancha}. Manda un fotógrafo de tu equipo: embarca y desembarca con el grupo, en el mismo lugar:` : `Tienes un paseo confirmado por Búzios Lanchas como fotógrafo, en ${p.lancha}. Embarcas y desembarcas junto con el grupo, en el mismo lugar:`, linhas: [`Fecha: ${p.data}`, `Horario: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.mapa ? [`Mapa: ${p.mapa}`] : []), ...(p.pessoas ? [`Personas: ${p.pessoas} + tú`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...(p.tel ? [`WhatsApp del cliente: ${p.tel}`] : []), ...usoF(p, "es")], nota: "El cliente también recibió tu contacto. Llega unos minutos antes. Tus paseos están en la app.", botao: "Ver mis paseos" }),
  },
  foto_alt: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `O passeio da ${p.lancha} em que você vai como fotógrafo mudou. Veja como ficou:`, linhas: [`Data: ${p.data}`, `Horário: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.mapa ? [`Mapa: ${p.mapa}`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...(p.tel ? [`WhatsApp do cliente: ${p.tel}`] : []), ...usoF(p, "pt")], nota: "Se não puder ir, fale com a Búzios Lanchas na hora.", botao: "Ver meus passeios" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `The ${p.lancha} tour where you are the photographer changed. Here is how it is now:`, linhas: [`Date: ${p.data}`, `Time: ${p.horario}`, ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), ...(p.mapa ? [`Map: ${p.mapa}`] : []), ...(p.cliente ? [`Client: ${p.cliente}`] : []), ...(p.tel ? [`Client's WhatsApp: ${p.tel}`] : []), ...usoF(p, "en")], nota: "If you can't make it, tell Búzios Lanchas right away.", botao: "See my tours" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `El paseo de ${p.lancha} en el que vas como fotógrafo cambió. Así quedó:`, linhas: [`Fecha: ${p.data}`, `Horario: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.mapa ? [`Mapa: ${p.mapa}`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...(p.tel ? [`WhatsApp del cliente: ${p.tel}`] : []), ...usoF(p, "es")], nota: "Si no puedes ir, avisa a Búzios Lanchas enseguida.", botao: "Ver mis paseos" }),
  },
  foto_vespera: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `Lembrete: amanhã você fotografa o passeio da ${p.lancha}.`, linhas: [`Data: ${p.data}`, `Horário: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.mapa ? [`Mapa: ${p.mapa}`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...(p.tel ? [`WhatsApp do cliente: ${p.tel}`] : []), ...usoF(p, "pt"), ...(p.falta ? ["Falta escolher no app quem da equipe vai"] : [])], nota: "Chegue uns minutos antes do horário.", botao: "Ver meus passeios" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `Reminder: tomorrow you photograph the ${p.lancha} tour.`, linhas: [`Date: ${p.data}`, `Time: ${p.horario}`, ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), ...(p.mapa ? [`Map: ${p.mapa}`] : []), ...(p.cliente ? [`Client: ${p.cliente}`] : []), ...(p.tel ? [`Client's WhatsApp: ${p.tel}`] : []), ...usoF(p, "en"), ...(p.falta ? ["Choose in the app who from your team goes"] : [])], nota: "Arrive a few minutes early.", botao: "See my tours" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Recordatorio: mañana fotografías el paseo de ${p.lancha}.`, linhas: [`Fecha: ${p.data}`, `Horario: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.mapa ? [`Mapa: ${p.mapa}`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...(p.tel ? [`WhatsApp del cliente: ${p.tel}`] : []), ...usoF(p, "es"), ...(p.falta ? ["Falta elegir en la app quién del equipo va"] : [])], nota: "Llega unos minutos antes.", botao: "Ver mis paseos" }),
  },
  foto_cli: {
    pt: p => p.emp ? ({ oi: `Olá, ${p.primeiro}!`, texto: `Você contratou a empresa de fotografia ${p.foto} para o seu passeio na ${p.lancha}. A empresa manda um dos fotógrafos dela, que embarca e desembarca junto com vocês, no mesmo local:`, linhas: [`Empresa: ${p.foto}`, ...(p.wa ? [`WhatsApp da empresa: ${p.wa}`] : []), ...(p.ig ? [`Instagram: @${p.ig}`] : []), `Data: ${p.data}`, `Horário: ${p.horario}`], nota: "O fotógrafo ocupa um lugar na lancha.", botao: "Ver minha reserva" }) : ({ oi: `Olá, ${p.primeiro}!`, texto: `Você contratou um fotógrafo para o seu passeio na ${p.lancha}. Segue o contato dele:`, linhas: [`Fotógrafo: ${p.foto}`, ...(p.wa ? [`WhatsApp: ${p.wa}`] : []), ...(p.ig ? [`Instagram: @${p.ig}`] : []), `Data: ${p.data}`, `Horário: ${p.horario}`], nota: "Ele embarca junto com vocês e desembarca no mesmo local. O fotógrafo ocupa um lugar na lancha.", botao: "Ver minha reserva" }),
    en: p => p.emp ? ({ oi: `Hi, ${p.primeiro}!`, texto: `You hired the photography company ${p.foto} for your tour on ${p.lancha}. The company sends one of its photographers, who boards and gets off with you, at the same place:`, linhas: [`Company: ${p.foto}`, ...(p.wa ? [`Company WhatsApp: ${p.wa}`] : []), ...(p.ig ? [`Instagram: @${p.ig}`] : []), `Date: ${p.data}`, `Time: ${p.horario}`], nota: "The photographer takes one seat on the boat.", botao: "See my booking" }) : ({ oi: `Hi, ${p.primeiro}!`, texto: `You hired a photographer for your tour on ${p.lancha}. Here is their contact:`, linhas: [`Photographer: ${p.foto}`, ...(p.wa ? [`WhatsApp: ${p.wa}`] : []), ...(p.ig ? [`Instagram: @${p.ig}`] : []), `Date: ${p.data}`, `Time: ${p.horario}`], nota: "They board with you and get off at the same place. The photographer takes one seat on the boat.", botao: "See my booking" }),
    es: p => p.emp ? ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Contrataste la empresa de fotografía ${p.foto} para tu paseo en ${p.lancha}. La empresa manda uno de sus fotógrafos, que embarca y desembarca con ustedes, en el mismo lugar:`, linhas: [`Empresa: ${p.foto}`, ...(p.wa ? [`WhatsApp de la empresa: ${p.wa}`] : []), ...(p.ig ? [`Instagram: @${p.ig}`] : []), `Fecha: ${p.data}`, `Horario: ${p.horario}`], nota: "El fotógrafo ocupa un lugar en la lancha.", botao: "Ver mi reserva" }) : ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Contrataste un fotógrafo para tu paseo en ${p.lancha}. Este es su contacto:`, linhas: [`Fotógrafo: ${p.foto}`, ...(p.wa ? [`WhatsApp: ${p.wa}`] : []), ...(p.ig ? [`Instagram: @${p.ig}`] : []), `Fecha: ${p.data}`, `Horario: ${p.horario}`], nota: "Embarca con ustedes y desembarca en el mismo lugar. El fotógrafo ocupa un lugar en la lancha.", botao: "Ver mi reserva" }),
  },
  mar_conf: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `O passeio da ${p.lancha} está confirmado. Guarde o horário:`, linhas: [`Data: ${p.data}`, `Horário: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.pessoas ? [`Pessoas: ${p.pessoas}`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...p.donos.map((d: any) => `Dono da lancha: ${d}`)], nota: "Se não puder ir, avise o dono da lancha na hora.", botao: "Abrir o app" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `The ${p.lancha} tour is confirmed. Note the time:`, linhas: [`Date: ${p.data}`, `Time: ${p.horario}`, ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), ...(p.pessoas ? [`People: ${p.pessoas}`] : []), ...(p.cliente ? [`Client: ${p.cliente}`] : []), ...p.donos.map((d: any) => `Boat owner: ${d}`)], nota: "If you can't make it, tell the boat owner right away.", botao: "Open the app" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `El paseo de ${p.lancha} está confirmado. Anota el horario:`, linhas: [`Fecha: ${p.data}`, `Horario: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.pessoas ? [`Personas: ${p.pessoas}`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...p.donos.map((d: any) => `Dueño de la lancha: ${d}`)], nota: "Si no puedes ir, avisa al dueño de la lancha enseguida.", botao: "Abrir la app" }),
  },
  mar_alt: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `O passeio da ${p.lancha} mudou. Veja como ficou:`, linhas: [`Data: ${p.data}`, `Horário: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.pessoas ? [`Pessoas: ${p.pessoas}`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...p.donos.map((d: any) => `Dono da lancha: ${d}`)], nota: "Se não puder ir, avise o dono da lancha na hora.", botao: "Abrir o app" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `The ${p.lancha} tour changed. Here is how it is now:`, linhas: [`Date: ${p.data}`, `Time: ${p.horario}`, ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), ...(p.pessoas ? [`People: ${p.pessoas}`] : []), ...(p.cliente ? [`Client: ${p.cliente}`] : []), ...p.donos.map((d: any) => `Boat owner: ${d}`)], nota: "If you can't make it, tell the boat owner right away.", botao: "Open the app" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `El paseo de ${p.lancha} cambió. Así quedó:`, linhas: [`Fecha: ${p.data}`, `Horario: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.pessoas ? [`Personas: ${p.pessoas}`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...p.donos.map((d: any) => `Dueño de la lancha: ${d}`)], nota: "Si no puedes ir, avisa al dueño de la lancha enseguida.", botao: "Abrir la app" }),
  },
  mar_vespera: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `Lembrete: amanhã tem passeio na ${p.lancha}.`, linhas: [`Data: ${p.data}`, `Horário: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.pessoas ? [`Pessoas: ${p.pessoas}`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...p.donos.map((d: any) => `Dono da lancha: ${d}`)], nota: "Se não puder ir, avise o dono da lancha na hora.", botao: "Abrir o app" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `Reminder: tomorrow there is a tour on ${p.lancha}.`, linhas: [`Date: ${p.data}`, `Time: ${p.horario}`, ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), ...(p.pessoas ? [`People: ${p.pessoas}`] : []), ...(p.cliente ? [`Client: ${p.cliente}`] : []), ...p.donos.map((d: any) => `Boat owner: ${d}`)], nota: "If you can't make it, tell the boat owner right away.", botao: "Open the app" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Recordatorio: mañana hay paseo en ${p.lancha}.`, linhas: [`Fecha: ${p.data}`, `Horario: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.pessoas ? [`Personas: ${p.pessoas}`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...p.donos.map((d: any) => `Dueño de la lancha: ${d}`)], nota: "Si no puedes ir, avisa al dueño de la lancha enseguida.", botao: "Abrir la app" }),
  },
  mar_inicio: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `Lembrete: hoje tem passeio na ${p.lancha}.`, linhas: [`Data: ${p.data}`, `Horário: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.pessoas ? [`Pessoas: ${p.pessoas}`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...p.donos.map((d: any) => `Dono da lancha: ${d}`)], nota: "Se não puder ir, avise o dono da lancha na hora.", botao: "Abrir o app" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `Reminder: there is a tour on ${p.lancha} today.`, linhas: [`Date: ${p.data}`, `Time: ${p.horario}`, ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), ...(p.pessoas ? [`People: ${p.pessoas}`] : []), ...(p.cliente ? [`Client: ${p.cliente}`] : []), ...p.donos.map((d: any) => `Boat owner: ${d}`)], nota: "If you can't make it, tell the boat owner right away.", botao: "Open the app" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Recordatorio: hoy hay paseo en ${p.lancha}.`, linhas: [`Fecha: ${p.data}`, `Horario: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(p.pessoas ? [`Personas: ${p.pessoas}`] : []), ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...p.donos.map((d: any) => `Dueño de la lancha: ${d}`)], nota: "Si no puedes ir, avisa al dueño de la lancha enseguida.", botao: "Abrir la app" }),
  },
  emb_mar: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `${p.nome}, marinheiro fixo da ${p.lancha}, mudou o local de embarque de um passeio.`, linhas: [`Data: ${p.data}`, `Horário: ${p.horario}`, ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...(p.antes ? [`Antes: ${p.antes}`] : []), `Agora: ${p.embarque}`], nota: p.temConta ? "O cliente tem conta e já recebeu o novo local no celular e por e-mail." : "O cliente não tem conta no app. O marinheiro recebeu o botão para avisar no WhatsApp; confira se ele avisou.", botao: "Abrir a agenda" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `${p.nome}, ${p.lancha}'s fixed skipper, changed a tour's boarding place.`, linhas: [`Date: ${p.data}`, `Time: ${p.horario}`, ...(p.cliente ? [`Client: ${p.cliente}`] : []), ...(p.antes ? [`Before: ${p.antes}`] : []), `Now: ${p.embarque}`], nota: p.temConta ? "The client has an account and already got the new place on the phone and by email." : "The client has no app account. The skipper got a button to tell them on WhatsApp; check that they did.", botao: "Open the schedule" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `${p.nome}, marinero fijo de ${p.lancha}, cambió el lugar de embarque de un paseo.`, linhas: [`Fecha: ${p.data}`, `Horario: ${p.horario}`, ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...(p.antes ? [`Antes: ${p.antes}`] : []), `Ahora: ${p.embarque}`], nota: p.temConta ? "El cliente tiene cuenta y ya recibió el nuevo lugar en el celular y por e-mail." : "El cliente no tiene cuenta en la app. El marinero recibió el botón para avisarle por WhatsApp; verifica que lo hizo.", botao: "Abrir la agenda" }),
  },
  saiu: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `${p.nome} não vai poder pilotar a ${p.lancha} neste passeio.`, linhas: [`Data: ${p.data}`, `Horário: ${p.horario}`, ...(p.pessoas ? [`Pessoas: ${p.pessoas}`] : []), ...(p.embarque ? [`Embarque: ${p.embarque}`] : [])], nota: "Abra a agenda e escolha outro marinheiro para este passeio.", botao: "Escolher outro marinheiro" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `${p.nome} can't drive ${p.lancha} on this trip.`, linhas: [`Date: ${p.data}`, `Time: ${p.horario}`, ...(p.pessoas ? [`People: ${p.pessoas}`] : []), ...(p.embarque ? [`Boarding: ${p.embarque}`] : [])], nota: "Open the schedule and choose another skipper for this trip.", botao: "Choose another skipper" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `${p.nome} no podrá pilotar ${p.lancha} en este paseo.`, linhas: [`Fecha: ${p.data}`, `Horario: ${p.horario}`, ...(p.pessoas ? [`Personas: ${p.pessoas}`] : []), ...(p.embarque ? [`Embarque: ${p.embarque}`] : [])], nota: "Abre la agenda y elige otro marinero para este paseo.", botao: "Elegir otro marinero" }),
  },
  embarque: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `O local de embarque do seu passeio na ${p.lancha} mudou.`, linhas: [`Novo local de embarque: ${p.embarque}`, ...(MAPA[p.embarque] ? [`Localização: ${MAPA[p.embarque]}`] : []), ...(TAXA[p.embarque] ? [taxa(p.embarque, "pt")] : []), `Data: ${p.data}`, `Horário: ${p.horario}`, "Búzios Lanchas: WhatsApp (21) 99927-2550"], nota: "Qualquer dúvida, fale com a gente. Bom passeio!", botao: "Ver minha reserva" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `The boarding place for your trip on ${p.lancha} has changed.`, linhas: [`New boarding place: ${p.embarque}`, ...(MAPA[p.embarque] ? [`Location: ${MAPA[p.embarque]}`] : []), ...(TAXA[p.embarque] ? [taxa(p.embarque, "en")] : []), `Date: ${p.data}`, `Time: ${p.horario}`, "Búzios Lanchas: WhatsApp +55 21 99927-2550"], nota: "Any questions, talk to us. Enjoy your trip!", botao: "See my booking" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `El lugar de embarque de tu paseo en ${p.lancha} cambió.`, linhas: [`Nuevo lugar de embarque: ${p.embarque}`, ...(MAPA[p.embarque] ? [`Ubicación: ${MAPA[p.embarque]}`] : []), ...(TAXA[p.embarque] ? [taxa(p.embarque, "es")] : []), `Fecha: ${p.data}`, `Horario: ${p.horario}`, "Búzios Lanchas: WhatsApp +55 21 99927-2550"], nota: "Cualquier duda, háblanos. ¡Buen paseo!", botao: "Ver mi reserva" }),
  },
  alterado: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `Sua reserva na ${p.lancha} foi alterada.`, linhas: [`Antes: ${resumo(p.antes, "pt")}`, `Agora: ${resumo(p.depois, "pt")}`, ...(p.cond ? [`Se o outro horário da lancha for vendido até as 20h de ${p.cond.ate}, o passeio fica assim. Se não for, volta para a diária completa, por R$ ${brl(p.cond.valor)}.`] : []), "O sinal que você já pagou continua valendo.", "Búzios Lanchas: WhatsApp (21) 99927-2550"], nota: "Qualquer dúvida, fale com a gente.", botao: "Ver minha reserva" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `Your booking on ${p.lancha} was changed.`, linhas: [`Before: ${resumo(p.antes, "en")}`, `Now: ${resumo(p.depois, "en")}`, ...(p.cond ? [`If the boat's other time slot is sold by 8 pm on ${p.cond.ate}, the tour stays like this. If not, it goes back to the full day, for R$ ${brl(p.cond.valor)}.`] : []), "The deposit you already paid is still valid.", "Búzios Lanchas: WhatsApp +55 21 99927-2550"], nota: "Any questions, talk to us.", botao: "See my booking" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Tu reserva en ${p.lancha} fue cambiada.`, linhas: [`Antes: ${resumo(p.antes, "es")}`, `Ahora: ${resumo(p.depois, "es")}`, ...(p.cond ? [`Si el otro horario de la lancha se vende hasta las 20 h del ${p.cond.ate}, el paseo queda así. Si no, vuelve al día completo, por R$ ${brl(p.cond.valor)}.`] : []), "La seña que ya pagaste sigue valiendo.", "Búzios Lanchas: WhatsApp +55 21 99927-2550"], nota: "Cualquier duda, háblanos.", botao: "Ver mi reserva" }),
  },
  avaliar: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `Obrigado por passear com a gente na ${p.lancha}! Conte como foi: avalie a lancha no Google e depois o marinheiro no app.`, linhas: [`Data: ${p.data}`, `Horário: ${p.horario}`, ...(p.cup ? [CUP_TXT.pt(p.cup)] : [])], nota: `${p.cup ? CUP_USO.pt + " " : ""}A avaliação leva menos de 1 minuto e ajuda outros clientes a escolher. Você pode alterá-la por até 7 dias.`, botao: "Avaliar o passeio" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `Thank you for touring with us on ${p.lancha}! Tell us how it went: review the boat on Google, then rate the skipper in the app.`, linhas: [`Date: ${p.data}`, `Time: ${p.horario}`, ...(p.cup ? [CUP_TXT.en(p.cup)] : [])], nota: `${p.cup ? CUP_USO.en + " " : ""}The review takes less than a minute and helps other guests choose. You can change it for up to 7 days.`, botao: "Rate the tour" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `¡Gracias por pasear con nosotros en ${p.lancha}! Cuéntanos cómo fue: evalúa la lancha en Google y después califica al marinero en la app.`, linhas: [`Fecha: ${p.data}`, `Horario: ${p.horario}`, ...(p.cup ? [CUP_TXT.es(p.cup)] : [])], nota: `${p.cup ? CUP_USO.es + " " : ""}La evaluación lleva menos de 1 minuto y ayuda a otros clientes a elegir. Puedes cambiarla hasta 7 días.`, botao: "Evaluar el paseo" }),
  },
  fim: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `Terminou um passeio na ${p.lancha}. ${p.fora ? "Confirme que ele foi concluído e que não há saldo pendente para liberar a avaliação do cliente." : "Confirme se ele aconteceu para liberar a avaliação do cliente."}`, linhas: [`Data: ${p.data}`, `Horário: ${p.horario}`, ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...(p.com ? [`💼 Comissão do vendedor ${p.com.nome}: ${COMV(p)}. Lembre de pagar depois de confirmar (Reservas › Histórico › Marcar comissão paga).`] : [])], nota: "Abra o app na aba Passeios: o passeio está no topo, em \"Passeios pendentes de confirmação\".", botao: "Confirmar o passeio" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `A tour on ${p.lancha} has ended. ${p.fora ? "Confirm it was completed with no balance due so the client can rate it." : "Confirm it happened so the client can rate it."}`, linhas: [`Date: ${p.data}`, `Time: ${p.horario}`, ...(p.cliente ? [`Client: ${p.cliente}`] : []), ...(p.com ? [`💼 Seller commission for ${p.com.nome}: ${COMV(p)}. Remember to pay it after confirming (Bookings › History › Mark commission paid).`] : [])], nota: "Open the app on the Tours tab: the tour is at the top, under \"Tours waiting for confirmation\".", botao: "Confirm the tour" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Terminó un paseo en ${p.lancha}. ${p.fora ? "Confirma que se completó y que no hay saldo pendiente para liberar la evaluación del cliente." : "Confirma si ocurrió para liberar la evaluación del cliente."}`, linhas: [`Fecha: ${p.data}`, `Horario: ${p.horario}`, ...(p.cliente ? [`Cliente: ${p.cliente}`] : []), ...(p.com ? [`💼 Comisión del vendedor ${p.com.nome}: ${COMV(p)}. Recuerda pagarla después de confirmar (Reservas › Historial › Marcar comisión pagada).`] : [])], nota: "Abre la app en la pestaña Paseos: el paseo está arriba, en \"Paseos pendientes de confirmación\".", botao: "Confirmar el paseo" }),
  },
  cred_novo: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `O sinal que você pagou virou um crédito para o seu próximo passeio na ${p.lancha}.`, linhas: [`Valor: ${p.valor}`, `Lancha: ${p.lancha}`, `Válido até: ${dataBR(p.ate)}`], nota: "Para usar, escolha a nova data e fale com a gente no WhatsApp (21) 99927-2550. O crédito também aparece em Meus passeios.", botao: "Abrir o app" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `The deposit you paid became a credit for your next tour on ${p.lancha}.`, linhas: [`Amount: ${p.valor}`, `Boat: ${p.lancha}`, `Valid until: ${dataBR(p.ate)}`], nota: "To use it, pick your new date and talk to us on WhatsApp +55 21 99927-2550. The credit also shows in My tours.", botao: "Open the app" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `La seña que pagaste se convirtió en un crédito para tu próximo paseo en ${p.lancha}.`, linhas: [`Valor: ${p.valor}`, `Lancha: ${p.lancha}`, `Válido hasta: ${dataBR(p.ate)}`], nota: "Para usarlo, elige la nueva fecha y habla con nosotros por WhatsApp +55 21 99927-2550. El crédito también aparece en Mis paseos.", botao: "Abrir la app" }),
  },
  cred_removido: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `O seu crédito na ${p.lancha} foi encerrado.`, linhas: [`Valor: ${p.valor}`, `Lancha: ${p.lancha}`, `Válido até: ${dataBR(p.ate)}`], nota: "Qualquer dúvida, fale com a gente no WhatsApp (21) 99927-2550.", botao: "Abrir o app" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `Your credit on ${p.lancha} was closed.`, linhas: [`Amount: ${p.valor}`, `Boat: ${p.lancha}`, `Valid until: ${dataBR(p.ate)}`], nota: "Any questions, talk to us on WhatsApp +55 21 99927-2550.", botao: "Open the app" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Tu crédito en ${p.lancha} fue cerrado.`, linhas: [`Valor: ${p.valor}`, `Lancha: ${p.lancha}`, `Válido hasta: ${dataBR(p.ate)}`], nota: "Cualquier duda, habla con nosotros por WhatsApp +55 21 99927-2550.", botao: "Abrir la app" }),
  },
  cred_revenda: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `A sua data na ${p.lancha} foi colocada à venda. Enquanto isso, o sinal que você pagou fica como crédito na sua conta.`, linhas: [`Data colocada à venda: ${dataBR(p.origem)}`, `Crédito: ${p.valor}`, `Válido até: ${dataBR(p.ate)}`], nota: "Se outra pessoa reservar a mesma lancha, data e horário, devolvemos o valor inteiro e o crédito é encerrado. Se não, o crédito continua valendo na mesma lancha. Qualquer dúvida, fale com a gente no WhatsApp (21) 99927-2550.", botao: "Abrir o app" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `Your date on ${p.lancha} is now up for sale. Meanwhile, the deposit you paid stays as credit in your account.`, linhas: [`Date up for sale: ${dataBR(p.origem)}`, `Credit: ${p.valor}`, `Valid until: ${dataBR(p.ate)}`], nota: "If someone else books the same boat, date and time, we refund the full amount and the credit is closed. If not, the credit stays valid on the same boat. Any questions, talk to us on WhatsApp +55 21 99927-2550.", botao: "Open the app" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Tu fecha en la ${p.lancha} quedó a la venta. Mientras tanto, la seña que pagaste queda como crédito en tu cuenta.`, linhas: [`Fecha a la venta: ${dataBR(p.origem)}`, `Crédito: ${p.valor}`, `Válido hasta: ${dataBR(p.ate)}`], nota: "Si otra persona reserva la misma lancha, fecha y horario, te devolvemos el valor completo y el crédito se cierra. Si no, el crédito sigue valiendo en la misma lancha. Cualquier duda, habla con nosotros por WhatsApp +55 21 99927-2550.", botao: "Abrir la app" }),
  },
  cred_revendida: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `Boa notícia: a sua data na ${p.lancha} foi reservada por outra pessoa.`, linhas: [`Data: ${dataBR(p.origem)}`, `Crédito encerrado: ${p.valor}`, `O valor inteiro que você pagou está sendo devolvido, pela mesma forma de pagamento.`], nota: "Pix volta para a conta de origem; no cartão, o estorno aparece na fatura (pode levar até duas faturas). Qualquer dúvida, fale com a gente no WhatsApp (21) 99927-2550.", botao: "Abrir o app" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `Good news: your date on ${p.lancha} was booked by someone else.`, linhas: [`Date: ${dataBR(p.origem)}`, `Credit closed: ${p.valor}`, `The full amount you paid is being refunded, using the same payment method.`], nota: "Pix goes back to the account it came from; on card, the refund shows on your statement (it may take up to two statements). Any questions, talk to us on WhatsApp +55 21 99927-2550.", botao: "Open the app" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Buena noticia: otra persona reservó tu fecha en la ${p.lancha}.`, linhas: [`Fecha: ${dataBR(p.origem)}`, `Crédito cerrado: ${p.valor}`, `Te estamos devolviendo el valor completo que pagaste, por el mismo medio de pago.`], nota: "El Pix vuelve a la cuenta de origen; con tarjeta, la devolución aparece en el resumen (puede tardar hasta dos resúmenes). Cualquier duda, habla con nosotros por WhatsApp +55 21 99927-2550.", botao: "Abrir la app" }),
  },
  cred_revenda_fim: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `O prazo de revenda da sua data na ${p.lancha} terminou sem outra reserva.`, linhas: [`Data: ${dataBR(p.origem)}`, `Crédito: ${p.valor}`, `Válido até: ${dataBR(p.ate)}`], nota: "O seu crédito continua valendo na mesma lancha. Quando escolher a nova data, fale com a gente no WhatsApp (21) 99927-2550.", botao: "Abrir o app" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `The resale period for your date on ${p.lancha} ended without another booking.`, linhas: [`Date: ${dataBR(p.origem)}`, `Credit: ${p.valor}`, `Valid until: ${dataBR(p.ate)}`], nota: "Your credit stays valid on the same boat. When you pick the new date, talk to us on WhatsApp +55 21 99927-2550.", botao: "Open the app" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `El plazo de reventa de tu fecha en la ${p.lancha} terminó sin otra reserva.`, linhas: [`Fecha: ${dataBR(p.origem)}`, `Crédito: ${p.valor}`, `Válido hasta: ${dataBR(p.ate)}`], nota: "Tu crédito sigue valiendo en la misma lancha. Cuando elijas la nueva fecha, habla con nosotros por WhatsApp +55 21 99927-2550.", botao: "Abrir la app" }),
  },
  cond_ok: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `Boa notícia: o outro horário da ${p.lancha} foi vendido, então o seu passeio fica confirmado como passeio de 4 horas`, linhas: [`Data: ${p.data}`, `Horário: ${p.horario}`, ...(p.resto > 0 ? [`Restante no embarque: R$ ${brl(p.resto)}, ${fr("pt", p)}`] : [])], nota: "Qualquer dúvida, fale com a gente no WhatsApp (21) 99927-2550.", botao: "Ver meu passeio" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `Good news: the other time slot of ${p.lancha} was sold, so your tour is confirmed for 4 hours`, linhas: [`Date: ${p.data}`, `Time: ${p.horario}`, ...(p.resto > 0 ? [`Balance at boarding: R$ ${brl(p.resto)}, ${fr("en", p)}`] : [])], nota: "Any questions, talk to us on WhatsApp +55 21 99927-2550.", botao: "See my tour" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Buena noticia: el otro horario de ${p.lancha} se vendió, así que tu paseo queda confirmado como paseo de 4 horas`, linhas: [`Fecha: ${p.data}`, `Horario: ${p.horario}`, ...(p.resto > 0 ? [`Saldo en el embarque: R$ ${brl(p.resto)}, ${fr("es", p)}`] : [])], nota: "Cualquier duda, habla con nosotros por WhatsApp +55 21 99927-2550.", botao: "Ver mi paseo" }),
  },
  cond_voltou: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `Como combinamos, o outro horário da ${p.lancha} não foi vendido, então o seu passeio voltou para a diária completa. O sinal que você pagou continua valendo.`, linhas: [`Data: ${p.data}`, `Horário: ${p.horario}`, `Valor total: R$ ${brl(p.valor)}`, ...(p.resto > 0 ? [`Restante no embarque: R$ ${brl(p.resto)}, ${fr("pt", p)}`] : [])], nota: "Qualquer dúvida, fale com a gente no WhatsApp (21) 99927-2550.", botao: "Ver meu passeio" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `As agreed, the other time slot of ${p.lancha} was not sold, so your tour is back to the full day. The deposit you paid is still valid.`, linhas: [`Date: ${p.data}`, `Time: ${p.horario}`, `Total: R$ ${brl(p.valor)}`, ...(p.resto > 0 ? [`Balance at boarding: R$ ${brl(p.resto)}, ${fr("en", p)}`] : [])], nota: "Any questions, talk to us on WhatsApp +55 21 99927-2550.", botao: "See my tour" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Como acordamos, el otro horario de ${p.lancha} no se vendió, así que tu paseo volvió al día completo. La seña que pagaste sigue valiendo.`, linhas: [`Fecha: ${p.data}`, `Horario: ${p.horario}`, `Total: R$ ${brl(p.valor)}`, ...(p.resto > 0 ? [`Saldo en el embarque: R$ ${brl(p.resto)}, ${fr("es", p)}`] : [])], nota: "Cualquier duda, habla con nosotros por WhatsApp +55 21 99927-2550.", botao: "Ver mi paseo" }),
  },
  cred_vence: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `Lembrete: o seu crédito na ${p.lancha} vence em breve.`, linhas: [`Valor: ${p.valor}`, `Lancha: ${p.lancha}`, `Válido até: ${dataBR(p.ate)}`], nota: "Para usar, escolha a nova data e fale com a gente no WhatsApp (21) 99927-2550. O crédito também aparece em Meus passeios.", botao: "Abrir o app" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `Reminder: your credit on ${p.lancha} expires soon.`, linhas: [`Amount: ${p.valor}`, `Boat: ${p.lancha}`, `Valid until: ${dataBR(p.ate)}`], nota: "To use it, pick your new date and talk to us on WhatsApp +55 21 99927-2550. The credit also shows in My tours.", botao: "Open the app" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Recordatorio: tu crédito en ${p.lancha} vence pronto.`, linhas: [`Valor: ${p.valor}`, `Lancha: ${p.lancha}`, `Válido hasta: ${dataBR(p.ate)}`], nota: "Para usarlo, elige la nueva fecha y habla con nosotros por WhatsApp +55 21 99927-2550. El crédito también aparece en Mis paseos.", botao: "Abrir la app" }),
  },
  cred_venceu: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `O seu crédito na ${p.lancha} venceu.`, linhas: [`Valor: ${p.valor}`, `Lancha: ${p.lancha}`, `Válido até: ${dataBR(p.ate)}`], nota: "Qualquer dúvida, fale com a gente no WhatsApp (21) 99927-2550.", botao: "Abrir o app" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `Your credit on ${p.lancha} has expired.`, linhas: [`Amount: ${p.valor}`, `Boat: ${p.lancha}`, `Valid until: ${dataBR(p.ate)}`], nota: "Any questions, talk to us on WhatsApp +55 21 99927-2550.", botao: "Open the app" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Tu crédito en ${p.lancha} venció.`, linhas: [`Valor: ${p.valor}`, `Lancha: ${p.lancha}`, `Válido hasta: ${dataBR(p.ate)}`], nota: "Cualquier duda, habla con nosotros por WhatsApp +55 21 99927-2550.", botao: "Abrir la app" }),
  },
  venceu_cli: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `O prazo para pagar o sinal da sua pré-reserva na ${p.lancha} terminou, e a lancha voltou a ficar disponível para outras pessoas.`, linhas: [`Data: ${p.data}`, `Horário: ${p.horario}`], nota: `Você ainda tem interesse? Se quiser, liberamos um novo prazo curto para o pagamento. É só responder no WhatsApp (21) 99927-2550.`, botao: "Abrir o app" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `The deadline to pay the deposit for your hold on ${p.lancha} has ended, and the boat is available to other people again.`, linhas: [`Date: ${p.data}`, `Time: ${p.horario}`], nota: `Are you still interested? If you like, we can give you a new short deadline to pay. Just reply on WhatsApp +55 21 99927-2550.`, botao: "Open the app" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Terminó el plazo para pagar la seña de tu pre-reserva en ${p.lancha}, y la lancha volvió a quedar disponible para otras personas.`, linhas: [`Fecha: ${p.data}`, `Horario: ${p.horario}`], nota: `¿Todavía te interesa? Si quieres, te damos un nuevo plazo corto para el pago. Solo responde por WhatsApp +55 21 99927-2550.`, botao: "Abrir la app" }),
  },
  venceu: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `A pré-reserva na ${p.lancha} venceu: o sinal não entrou no prazo. O app apagou a pré-reserva e a data voltou a ficar livre no site.`, linhas: [`Data: ${p.data}`, `Horário: ${p.horario}`, ...(p.cliente ? [`Cliente: ${p.cliente}`] : [])], nota: "Se o cliente ainda quiser, crie o passeio de novo no app.", botao: "Abrir o app" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `The hold on ${p.lancha} expired: no deposit within the deadline. The app deleted the hold and the date is free again on the website.`, linhas: [`Date: ${p.data}`, `Time: ${p.horario}`, ...(p.cliente ? [`Client: ${p.cliente}`] : [])], nota: "If the client still wants it, create the trip again in the app.", botao: "Open the app" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `La pre-reserva en ${p.lancha} venció: la seña no entró en el plazo. La app borró la pre-reserva y la fecha volvió a quedar libre en el sitio.`, linhas: [`Fecha: ${p.data}`, `Horario: ${p.horario}`, ...(p.cliente ? [`Cliente: ${p.cliente}`] : [])], nota: "Si el cliente todavía quiere, crea el paseo de nuevo en la app.", botao: "Abrir la app" }),
  },
  inicio: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `Seu passeio na ${p.lancha} começa em breve!`, linhas: [`Data: ${p.data}`, `Horário: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(MAPA[p.embarque] ? [`Localização: ${MAPA[p.embarque]}`] : []), ...(TAXA[p.embarque] ? [taxa(p.embarque, "pt")] : []), ...(p.donos || []).map((d: string) => `Dono da lancha: ${d}`), ...(p.buzios ? ["Búzios Lanchas: WhatsApp (21) 99927-2550"] : [])], nota: (p.donos || []).length ? "Chegue ao local de embarque uns 10 minutos antes. Qualquer imprevisto, fale com o dono da lancha. Bom passeio!" : "Chegue ao local de embarque uns 10 minutos antes. Qualquer imprevisto, fale com a gente. Bom passeio!" /* revisão 25/12: lancha própria (Miss Bardot) não tem dono para o cliente procurar */, botao: "Ver minha reserva" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `Your tour on ${p.lancha} starts soon!`, linhas: [`Date: ${p.data}`, `Time: ${p.horario}`, ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), ...(MAPA[p.embarque] ? [`Location: ${MAPA[p.embarque]}`] : []), ...(TAXA[p.embarque] ? [taxa(p.embarque, "en")] : []), ...(p.donos || []).map((d: string) => `Boat owner: ${d}`), ...(p.buzios ? ["Búzios Lanchas: WhatsApp +55 21 99927-2550"] : [])], nota: (p.donos || []).length ? "Please be at the boarding place about 10 minutes early. If anything comes up, talk to the boat owner. Enjoy your tour!" : "Please be at the boarding place about 10 minutes early. If anything comes up, talk to us. Enjoy your tour!" /* revisão 25/12: lancha própria (Miss Bardot) não tem dono para o cliente procurar */, botao: "See my booking" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `¡Tu paseo en ${p.lancha} empieza pronto!`, linhas: [`Fecha: ${p.data}`, `Horario: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(MAPA[p.embarque] ? [`Ubicación: ${MAPA[p.embarque]}`] : []), ...(TAXA[p.embarque] ? [taxa(p.embarque, "es")] : []), ...(p.donos || []).map((d: string) => `Dueño de la lancha: ${d}`), ...(p.buzios ? ["Búzios Lanchas: WhatsApp +55 21 99927-2550"] : [])], nota: (p.donos || []).length ? "Llega al lugar de embarque unos 10 minutos antes. Ante cualquier imprevisto, habla con el dueño de la lancha. ¡Buen paseo!" : "Llega al lugar de embarque unos 10 minutos antes. Ante cualquier imprevisto, háblanos. ¡Buen paseo!" /* revisão 25/12: lancha própria (Miss Bardot) não tem dono para o cliente procurar */, botao: "Ver mi reserva" }),
  },
  avisarCli: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `O passeio de ${p.cliente || "um cliente"} na ${p.lancha} começa em breve. O cliente ainda não tem conta na Búzios Lanchas, então não recebe o aviso automático.`, linhas: [`Data: ${p.data}`, `Horário: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : [])], nota: "Abra o app e mande para ele no WhatsApp a mensagem pronta com o local, a localização, os contatos e o link para se cadastrar e avaliar a lancha e o marinheiro.", botao: "Mandar o aviso ao cliente" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `${p.cliente || "A client"}'s tour on ${p.lancha} starts soon. The client has no Búzios Lanchas account yet, so they don't get the automatic reminder.`, linhas: [`Date: ${p.data}`, `Time: ${p.horario}`, ...(p.embarque ? [`Boarding: ${p.embarque}`] : [])], nota: "Open the app and send them the ready WhatsApp message with the place, location, contacts and the link to sign up and rate the boat and skipper.", botao: "Send the reminder to the client" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `El paseo de ${p.cliente || "un cliente"} en ${p.lancha} empieza pronto. El cliente todavía no tiene cuenta en Búzios Lanchas, así que no recibe el aviso automático.`, linhas: [`Fecha: ${p.data}`, `Horario: ${p.horario}`, ...(p.embarque ? [`Embarque: ${p.embarque}`] : [])], nota: "Abre la app y mándale por WhatsApp el mensaje listo con el lugar, la ubicación, los contactos y el enlace para registrarse y calificar la lancha y al marinero.", botao: "Mandar el aviso al cliente" }),
  },
  cliente: {
    pt: p => ({ oi: `Olá, ${p.primeiro}!`, texto: `Sua reserva na ${p.lancha} está confirmada.`, linhas: [`Data: ${p.data}`, `Horário: ${p.horario}`, ...(p.pessoas ? [`Pessoas: ${p.pessoas}`] : []), ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(MAPA[p.embarque] ? [`Localização: ${MAPA[p.embarque]}`] : []), ...(TAXA[p.embarque] ? [taxa(p.embarque, "pt")] : []), ...(p.resto ? [`Na hora do embarque, pague ao responsável pela lancha o restante: ${p.resto}, ${fr("pt", p)}`] : []), ...(p.donos || []).map((d: string) => `Dono da lancha: ${d}`), ...(p.recibo ? ["O recibo e termo de aceite já está no app, em Meus passeios: toque em Ver minha reserva e depois em Recibo e termo de aceite."] : []), "Búzios Lanchas: WhatsApp (21) 99927-2550"], nota: (p.donos || []).length ? "Combine os detalhes do passeio direto com o dono da lancha. Qualquer dúvida, fale com a gente. Bom passeio!" : "Qualquer dúvida sobre o passeio, fale com a gente. Bom passeio!" /* revisão 25/12: lancha própria (Miss Bardot) não tem dono para o cliente procurar */, botao: "Ver minha reserva" }),
    en: p => ({ oi: `Hi, ${p.primeiro}!`, texto: `Your booking on ${p.lancha} is confirmed.`, linhas: [`Date: ${p.data}`, `Time: ${p.horario}`, ...(p.pessoas ? [`People: ${p.pessoas}`] : []), ...(p.embarque ? [`Boarding: ${p.embarque}`] : []), ...(MAPA[p.embarque] ? [`Location: ${MAPA[p.embarque]}`] : []), ...(TAXA[p.embarque] ? [taxa(p.embarque, "en")] : []), ...(p.resto ? [`At boarding, pay the balance to the boat's crew: ${p.resto}, ${fr("en", p)}`] : []), ...(p.donos || []).map((d: string) => `Boat owner: ${d}`), ...(p.recibo ? ["Your receipt and acceptance of terms is ready in the app, under My tours: tap See my booking and then Receipt and acceptance of terms."] : []), "Búzios Lanchas: WhatsApp +55 21 99927-2550"], nota: (p.donos || []).length ? "Arrange the trip details directly with the boat owner. Any questions, talk to us. Enjoy your trip!" : "Any questions about the trip, talk to us. Enjoy your trip!" /* revisão 25/12: lancha própria (Miss Bardot) não tem dono para o cliente procurar */, botao: "See my booking" }),
    es: p => ({ oi: `¡Hola, ${p.primeiro}!`, texto: `Tu reserva en ${p.lancha} está confirmada.`, linhas: [`Fecha: ${p.data}`, `Horario: ${p.horario}`, ...(p.pessoas ? [`Personas: ${p.pessoas}`] : []), ...(p.embarque ? [`Embarque: ${p.embarque}`] : []), ...(MAPA[p.embarque] ? [`Ubicación: ${MAPA[p.embarque]}`] : []), ...(TAXA[p.embarque] ? [taxa(p.embarque, "es")] : []), ...(p.resto ? [`Al embarcar, paga el resto al responsable de la lancha: ${p.resto}, ${fr("es", p)}`] : []), ...(p.donos || []).map((d: string) => `Dueño de la lancha: ${d}`), ...(p.recibo ? ["El recibo y aceptación de términos ya está en la app, en Mis paseos: toca Ver mi reserva y luego Recibo y aceptación de términos."] : []), "Búzios Lanchas: WhatsApp +55 21 99927-2550"], nota: (p.donos || []).length ? "Coordina los detalles del paseo directamente con el dueño de la lancha. Cualquier duda, háblanos. ¡Buen paseo!" : "Cualquier duda sobre el paseo, háblanos. ¡Buen paseo!" /* revisão 25/12: lancha própria (Miss Bardot) não tem dono para o cliente procurar */, botao: "Ver mi reserva" }),
  },
};
/* assunto de cada e-mail dizendo o motivo (Rodrigo 2026-10-22); o modelo do Supabase usa .Data.assunto quando existe */
const dd = (p: any) => (p.data ? ` · ${p.data}` : "");
const qa = (p: any, l: string) => (p.o?.tipo && p.o.tipo !== "site" && quemTxt(p.o, l) ? ` · ${quemTxt(p.o, l)}` : ""); /* assunto: quem trouxe (fora o site direto) */
const ASSUNTO: Record<string, Record<string, (p: any) => string>> = {
  foto_novo: { pt: () => "Você agora é fotógrafo da Búzios Lanchas", en: () => "You are now a Búzios Lanchas photographer", es: () => "Ahora eres fotógrafo de Búzios Lanchas" },
  cond_ok: { pt: p => `Passeio de 4 horas confirmado: ${p.lancha}${dd(p)}`, en: p => `4-hour tour confirmed: ${p.lancha}${dd(p)}`, es: p => `Paseo de 4 horas confirmado: ${p.lancha}${dd(p)}` },
  cond_voltou: { pt: p => `Seu passeio voltou para a diária: ${p.lancha}${dd(p)}`, en: p => `Your tour is back to the full day: ${p.lancha}${dd(p)}`, es: p => `Tu paseo volvió al día completo: ${p.lancha}${dd(p)}` },
  dono: { pt: p => `Passeio confirmado: ${p.lancha}${dd(p)}`, en: p => `Tour confirmed: ${p.lancha}${dd(p)}`, es: p => `Paseo confirmado: ${p.lancha}${dd(p)}` },
  pedido: { pt: p => `Nova reserva pelo site: ${p.lancha}${dd(p)}${qa(p, "pt")}`, en: p => `New booking request: ${p.lancha}${dd(p)}${qa(p, "en")}`, es: p => `Nueva reserva por el sitio: ${p.lancha}${dd(p)}${qa(p, "es")}` },
  op_pedido: { pt: p => p.quem ? `Venda de ${p.quem} para aprovar: ${p.lancha}${dd(p)}` : `Pedido do Lucas para aprovar: ${p.lancha}${dd(p)}`, en: p => p.quem ? `Sale from ${p.quem} to approve: ${p.lancha}${dd(p)}` : `Request from Lucas to approve: ${p.lancha}${dd(p)}`, es: p => p.quem ? `Venta de ${p.quem} para aprobar: ${p.lancha}${dd(p)}` : `Pedido de Lucas para aprobar: ${p.lancha}${dd(p)}` },
  op_pre: { pt: p => `Pré-reserva do Lucas: ${p.lancha}${dd(p)}`, en: p => `Pre-booking by Lucas: ${p.lancha}${dd(p)}`, es: p => `Pre-reserva de Lucas: ${p.lancha}${dd(p)}` },
  op_comprovante: { pt: p => `Comprovante do Lucas para conferir: ${p.lancha}${dd(p)}`, en: p => `Receipt from Lucas to check: ${p.lancha}${dd(p)}`, es: p => `Comprobante de Lucas para revisar: ${p.lancha}${dd(p)}` },
  op_alteracao: { pt: p => `Alteração do Lucas para aprovar: ${p.lancha}${dd(p)}`, en: p => `Change from Lucas to approve: ${p.lancha}${dd(p)}`, es: p => `Cambio de Lucas para aprobar: ${p.lancha}${dd(p)}` },
  mar: { pt: p => `Você vai pilotar: ${p.lancha}${dd(p)}`, en: p => `You will skipper: ${p.lancha}${dd(p)}`, es: p => `Vas a pilotar: ${p.lancha}${dd(p)}` },
  ajud: { pt: p => `Escalado como ajudante: ${p.lancha}${dd(p)}`, en: p => `Assigned as deckhand: ${p.lancha}${dd(p)}`, es: p => `Asignado como ayudante: ${p.lancha}${dd(p)}` },
  mar_lista: { pt: p => `Sua agenda de passeios (${p.itens.length})`, en: p => `Your tour schedule (${p.itens.length})`, es: p => `Tu agenda de paseos (${p.itens.length})` },
  merc_conf: { pt: p => `Entrega de bebidas paga: ${p.lancha}${dd(p)}`, en: p => `Paid drinks delivery: ${p.lancha}${dd(p)}`, es: p => `Entrega de bebidas pagada: ${p.lancha}${dd(p)}` },
  merc_alt: { pt: p => `Entrega mudou: ${p.lancha}${dd(p)}`, en: p => `Delivery changed: ${p.lancha}${dd(p)}`, es: p => `La entrega cambió: ${p.lancha}${dd(p)}` },
  merc_vespera: { pt: p => `Amanhã tem entrega: ${p.lancha}${dd(p)}`, en: p => `Delivery tomorrow: ${p.lancha}${dd(p)}`, es: p => `Mañana hay entrega: ${p.lancha}${dd(p)}` },
  merc_cli: { pt: p => `Seu pedido no ${p.merc}: ${p.lancha}${dd(p)}`, en: p => `Your order with ${p.merc}: ${p.lancha}${dd(p)}`, es: p => `Tu pedido en ${p.merc}: ${p.lancha}${dd(p)}` },
  bar_conf: { pt: p => `Passeio com barman confirmado: ${p.lancha}${dd(p)}`, en: p => `Tour with bartender confirmed: ${p.lancha}${dd(p)}`, es: p => `Paseo con barman confirmado: ${p.lancha}${dd(p)}` },
  bar_alt: { pt: p => `Passeio mudou: ${p.lancha}${dd(p)}`, en: p => `Tour changed: ${p.lancha}${dd(p)}`, es: p => `El paseo cambió: ${p.lancha}${dd(p)}` },
  bar_vespera: { pt: p => `Amanhã tem barman: ${p.lancha}${dd(p)}`, en: p => `Bartender tomorrow: ${p.lancha}${dd(p)}`, es: p => `Mañana hay barman: ${p.lancha}${dd(p)}` },
  bar_cli: { pt: p => `Seu barman do passeio: ${p.lancha}${dd(p)}`, en: p => `Your tour bartender: ${p.lancha}${dd(p)}`, es: p => `Tu barman del paseo: ${p.lancha}${dd(p)}` },
  foto_conf: { pt: p => `Passeio confirmado como fotógrafo: ${p.lancha}${dd(p)}`, en: p => `Tour confirmed as photographer: ${p.lancha}${dd(p)}`, es: p => `Paseo confirmado como fotógrafo: ${p.lancha}${dd(p)}` },
  foto_alt: { pt: p => `Passeio mudou: ${p.lancha}${dd(p)}`, en: p => `Tour changed: ${p.lancha}${dd(p)}`, es: p => `El paseo cambió: ${p.lancha}${dd(p)}` },
  foto_vespera: { pt: p => `Amanhã tem passeio: ${p.lancha}${dd(p)}`, en: p => `Tour tomorrow: ${p.lancha}${dd(p)}`, es: p => `Mañana hay paseo: ${p.lancha}${dd(p)}` },
  foto_cli: { pt: p => `Seu fotógrafo do passeio: ${p.lancha}${dd(p)}`, en: p => `Your tour photographer: ${p.lancha}${dd(p)}`, es: p => `Tu fotógrafo del paseo: ${p.lancha}${dd(p)}` },
  mar_conf: { pt: p => `Passeio confirmado: ${p.lancha}${dd(p)}`, en: p => `Tour confirmed: ${p.lancha}${dd(p)}`, es: p => `Paseo confirmado: ${p.lancha}${dd(p)}` },
  mar_alt: { pt: p => `Passeio mudou: ${p.lancha}${dd(p)}`, en: p => `Tour changed: ${p.lancha}${dd(p)}`, es: p => `El paseo cambió: ${p.lancha}${dd(p)}` },
  mar_vespera: { pt: p => `Amanhã tem passeio: ${p.lancha}${dd(p)}`, en: p => `Tour tomorrow: ${p.lancha}${dd(p)}`, es: p => `Mañana hay paseo: ${p.lancha}${dd(p)}` },
  mar_inicio: { pt: p => `Passeio hoje: ${p.lancha}${dd(p)}`, en: p => `Tour today: ${p.lancha}${dd(p)}`, es: p => `Paseo hoy: ${p.lancha}${dd(p)}` },
  saiu: { pt: p => `Marinheiro saiu do passeio: ${p.lancha}${dd(p)}`, en: p => `Skipper left the tour: ${p.lancha}${dd(p)}`, es: p => `El marinero dejó el paseo: ${p.lancha}${dd(p)}` },
  emb_mar: { pt: p => `Marinheiro mudou o embarque: ${p.lancha}${dd(p)}`, en: p => `Skipper changed the boarding place: ${p.lancha}${dd(p)}`, es: p => `El marinero cambió el embarque: ${p.lancha}${dd(p)}` },
  embarque: { pt: p => `Novo local de embarque: ${p.lancha}${dd(p)}`, en: p => `New boarding place: ${p.lancha}${dd(p)}`, es: p => `Nuevo lugar de embarque: ${p.lancha}${dd(p)}` },
  alterado: { pt: p => `Reserva alterada: ${p.lancha}${dd(p)}`, en: p => `Booking changed: ${p.lancha}${dd(p)}`, es: p => `Reserva cambiada: ${p.lancha}${dd(p)}` },
  avaliar: { pt: p => `Avalie o seu passeio na ${p.lancha}`, en: p => `Rate your tour on ${p.lancha}`, es: p => `Califica tu paseo en ${p.lancha}` },
  fim: { pt: p => `Passeio terminou, confirme: ${p.lancha}${dd(p)}`, en: p => `Tour ended, please confirm: ${p.lancha}${dd(p)}`, es: p => `Paseo terminado, confirma: ${p.lancha}${dd(p)}` },
  cred_novo: { pt: p => `Você tem um crédito na ${p.lancha}`, en: p => `You have a credit on ${p.lancha}`, es: p => `Tienes un crédito en ${p.lancha}` },
  cred_removido: { pt: p => `Crédito encerrado: ${p.lancha}`, en: p => `Credit closed: ${p.lancha}`, es: p => `Crédito cerrado: ${p.lancha}` },
  cred_revenda: { pt: p => `Sua data na ${p.lancha} está à venda`, en: p => `Your date on ${p.lancha} is up for sale`, es: p => `Tu fecha en la ${p.lancha} está a la venta` },
  cred_revendida: { pt: p => `Sua data na ${p.lancha} foi vendida: estorno a caminho`, en: p => `Your date on ${p.lancha} was sold: refund on the way`, es: p => `Tu fecha en la ${p.lancha} se vendió: devolución en camino` },
  cred_revenda_fim: { pt: p => `Sua data na ${p.lancha} não foi vendida: o crédito continua`, en: p => `Your date on ${p.lancha} was not sold: your credit stays`, es: p => `Tu fecha en la ${p.lancha} no se vendió: el crédito sigue` },
  cred_vence: { pt: p => `Seu crédito vence em breve: ${p.lancha}`, en: p => `Your credit expires soon: ${p.lancha}`, es: p => `Tu crédito vence pronto: ${p.lancha}` },
  cred_venceu: { pt: p => `Crédito vencido: ${p.lancha}`, en: p => `Credit expired: ${p.lancha}`, es: p => `Crédito vencido: ${p.lancha}` },
  venceu_cli: { pt: p => `Prazo do sinal encerrado: ${p.lancha}${dd(p)}`, en: p => `Deposit deadline ended: ${p.lancha}${dd(p)}`, es: p => `Plazo de la seña terminado: ${p.lancha}${dd(p)}` },
  venceu: { pt: p => `Pré-reserva vencida: ${p.lancha}${dd(p)}`, en: p => `Hold expired: ${p.lancha}${dd(p)}`, es: p => `Pre-reserva vencida: ${p.lancha}${dd(p)}` },
  inicio: { pt: p => `Seu passeio começa em breve: ${p.lancha}`, en: p => `Your tour starts soon: ${p.lancha}`, es: p => `Tu paseo empieza pronto: ${p.lancha}` },
  avisarCli: { pt: p => `Avise o cliente: passeio em breve na ${p.lancha}`, en: p => `Remind the client: tour soon on ${p.lancha}`, es: p => `Avisa al cliente: paseo pronto en ${p.lancha}` },
  cliente: { pt: p => `Reserva confirmada: ${p.lancha}${dd(p)}`, en: p => `Booking confirmed: ${p.lancha}${dd(p)}`, es: p => `Reserva confirmada: ${p.lancha}${dd(p)}` },
};
async function mandarEmail(userId: string, tipo: "merc_conf" | "merc_alt" | "merc_vespera" | "merc_cli" | "bar_conf" | "bar_alt" | "bar_vespera" | "bar_cli" | "foto_novo" | "foto_conf" | "foto_alt" | "foto_vespera" | "foto_cli" | "dono" | "cliente" | "pedido" | "mar" | "saiu" | "embarque" | "alterado" | "avaliar" | "fim" | "inicio" | "avisarCli" | "venceu" | "venceu_cli" | "op_pedido" | "op_pre" | "op_alteracao" | "op_comprovante" | "emb_mar" | "cred_novo" | "cred_removido" | "cred_revenda" | "cred_revendida" | "cred_revenda_fim" | "cred_vence" | "cred_venceu" | "cond_ok" | "cond_voltou" | "mar_conf" | "mar_alt" | "mar_vespera" | "mar_inicio" | "mar_lista" | "ajud", p: any) {
  const { data } = await db.auth.admin.getUserById(userId);
  const u = data?.user;
  if (!u?.email || !u.email_confirmed_at || /@sem-email\.lanchaembuzios\.com\.br$/.test(u.email)) return false; // conta só com WhatsApp: sem e-mail de verdade
  const meta = { ...(u.user_metadata || {}) };
  let lang = ["pt", "en", "es"].includes(meta.lang) ? meta.lang : "pt";
  // revisão 25/12: conta sem idioma (ou "pt") e telefone de fora: o e-mail saía em português enquanto o WhatsApp ia em inglês ou
  // espanhol. Mesma regra do WhatsApp (langCli): o DDI decide quando o idioma da conta não serve.
  try {
    const w = waNum((await db.from("clientes").select("whatsapp").eq("user_id", userId).maybeSingle()).data?.whatsapp);
    if (w) lang = langCli(["pt", "en", "es"].includes(meta.lang) ? meta.lang : null, w);
  } catch (_) { /* fica o idioma da conta */ }
  const nome = p.nomes?.[userId] || meta.nome || meta.full_name || "";
  const msg = { lang, ...MAIL[tipo][lang]({ ...p, ...(p.itensRaw ? { lista: mercLista(p.itensRaw, lang) } : {}), horario: horario(p.b, p.a, lang), primeiro: String(nome).trim().split(" ")[0] || "" }) };
  msg.oi = msg.oi.replace(/, !$/, "!"); /* sem nome: só "Olá!" */
  const assunto = ASSUNTO[tipo]?.[lang]?.(p) || null;
  await db.auth.admin.updateUserById(u.id, { user_metadata: { ...meta, msg, assunto } });
  const { error } = await db.auth.signInWithOtp({ email: u.email, options: { shouldCreateUser: false, emailRedirectTo: "https://www.lanchaembuzios.com.br/login/" } });
  await db.auth.admin.updateUserById(u.id, { user_metadata: { ...meta, msg: null, assunto: null } });
  if (error) { console.error("email", tipo, error.message); return false; }
  return true;
}

// comissão do vendedor no aviso de fim (Rodrigo 2026-10-23: lembrar de pagar o vendedor)
const COMV = (p: any) => `R$ ${Number(p.com.valor).toLocaleString("pt-BR")}`;
async function comissaoDe(bid: number) {
  const { data: pd } = await db.from("pedidos").select("vendedor, vendedor_cod, preco_base, preco_cliente, comissao_paga").eq("bloqueio_id", bid).maybeSingle();
  const valor = pd && pd.vendedor && !pd.comissao_paga ? Number(pd.preco_cliente || 0) - Number(pd.preco_base || 0) : 0;
  if (!(valor > 0)) return null;
  const nome = (await db.from("perfis").select("nome").eq("user_id", pd.vendedor).maybeSingle()).data?.nome
    || (await db.from("clientes").select("nome").eq("user_id", pd.vendedor).maybeSingle()).data?.nome || pd.vendedor_cod || "vendedor";
  return { nome: String(nome).trim().split(" ")[0], valor };
}
// fim do passeio no horário de Búzios (UTC-3): hora_fim combinada, senão o fim do horário padrão; a noite só conta no dia seguinte
const FIM: Record<string, number> = { manha: 14, tarde: 18, dia: 17, noite: 99 };
const FORA_DESDE = "2026-10-21"; // passeios de fora: o dono confirma a partir desta data (os antigos não entram)
async function fins() {
  const agora = new Date(Date.now() - 3 * 3600 * 1000), hoje = agora.toISOString().slice(0, 10), hora = agora.getUTCHours() + agora.getUTCMinutes() / 60;
  const d0 = new Date(agora.getTime() - 3 * 86400 * 1000).toISOString().slice(0, 10);
  const { data: bs, error } = await db.from("bloqueios").select("id, lancha, data, horario, anotacoes(origem, cliente, cliente_conta, hora_ini, hora_fim, valor, sinal), realizados(aconteceu), fim_avisos(bloqueio_id)").gte("data", d0).lte("data", hoje);
  if (error) { console.error("fim", error.message); return 0; }
  const um = (x: any) => Array.isArray(x) ? x[0] : x;
  const prontos = (bs || []).filter(b => {
    const a = um(b.anotacoes);
    if (!a || !(a.origem === "buzios" || b.data >= FORA_DESDE) || um(b.realizados) || um(b.fim_avisos)) return false;
    // fim como instante, em horas desde a meia-noite do dia do passeio (revisão 2026-12-21): passeio que atravessa a meia-noite
    // (virada 22h às 5h) termina no dia seguinte; antes ele era dado como terminado às 5h do próprio dia, 17 h antes do embarque
    const hm = (x: unknown) => (([h, m]) => h + (m || 0) / 60)(String(x).split(":").map(Number));
    const fh = a.hora_fim ? hm(a.hora_fim) : null, ih = a.hora_ini ? hm(a.hora_ini) : null;
    let fim = fh == null ? (b.horario === "noite" ? 29 : FIM[b.horario] ?? 99) : fh + ((ih != null ? fh <= ih : b.horario === "noite" && fh < 12) ? 24 : 0);
    // nada de aviso de madrugada (23h às 7h): passeio que termina nesse intervalo conta como terminado às 7h
    const hd = fim % 24; if (hd >= 23) fim += 31 - hd; else if (hd < 7) fim += 7 - hd;
    return (Date.parse(hoje) - Date.parse(b.data)) / 864e5 * 24 + hora >= fim;
  });
  if (!prontos.length) return 0;
  const { data: novos } = await db.from("fim_avisos").upsert(prontos.map(b => ({ bloqueio_id: b.id })), { onConflict: "bloqueio_id", ignoreDuplicates: true }).select("bloqueio_id");
  const ok = new Set((novos || []).map(n => n.bloqueio_id));
  // passeio da Búzios Lanchas: avisa o administrador; passeio de fora: avisa os donos da lancha
  const { data: ads } = await db.from("admins").select("user_id");
  const adms = (ads || []).map(a => a.user_id);
  const nomes = new Map<string, string>(), donos = new Map<string, string[]>();
  for (const l of new Set(prontos.map(b => b.lancha))) {
    nomes.set(l, (await db.from("lanchas").select("nome").eq("slug", l).maybeSingle()).data?.nome || l);
    donos.set(l, ((await db.from("donos").select("user_id").eq("lancha", l)).data || []).map(d => d.user_id));
  }
  let n = 0;
  const todos = [...new Set([...adms, ...[...donos.values()].flat()])];
  const { data: ps } = await db.from("perfis").select("user_id, nome").in("user_id", todos.length ? todos : ["00000000-0000-0000-0000-000000000000"]);
  const nomesPs = Object.fromEntries((ps || []).map(x => [x.user_id, x.nome]));
  for (const b of prontos.filter(b => ok.has(b.id))) {
    const a = um(b.anotacoes), fora = a?.origem !== "buzios", alvo = fora ? donos.get(b.lancha) || [] : adms;
    // Passeio da Búzios (Rodrigo 2026-11-18, antes só a Miss Bardot): terminou, está concluído sozinho e já pede a avaliação
    // ao cliente com conta (celular e e-mail); sem conta, o WhatsApp oficial manda o pedido de avaliação. O administrador não confirma mais.
    if (!fora) {
      const auto = await autoConfirma(b, a, nomes.get(b.lancha) || b.lancha).catch(e => (console.error("auto", e), false));
      if (auto) continue;
    }
    const com = fora ? null : await comissaoDe(b.id).catch(e => (console.error("comissao", e), null)); // só o administrador paga comissão
    n += await enviar(alvo, "fim", { id: b.id, lancha: nomes.get(b.lancha), data: b.data, horario: b.horario, cliente: a?.cliente || "", fora, com }, "/login/");
    // também por e-mail, para confirmar o quanto antes mesmo sem o aviso no celular
    for (const ad of alvo) await mandarEmail(ad, "fim", { b, a, lancha: nomes.get(b.lancha), data: dataBR(b.data), cliente: a?.cliente || "", fora, com, nomes: nomesPs }).catch(e => console.error(e));
  }
  return n;
}

// cliente reclamou na conversa (o servidor grava em avaliacao_pausada): nenhum pedido de avaliação para esse passeio (Rodrigo 2026-11-20)
async function avaliacaoPausada(bid: number) {
  const { data, error } = await db.from("avaliacao_pausada").select("bloqueio_id").eq("bloqueio_id", bid).maybeSingle();
  if (error) { console.error("avaliacao_pausada", error.message); return false; }
  return !!data;
}

async function autoConfirma(b: any, a: any, lancha: string) {
  const { error } = await db.from("realizados").upsert({ bloqueio_id: b.id, aconteceu: true, por: null }, { onConflict: "bloqueio_id", ignoreDuplicates: true });
  if (error) { console.error("auto realizados", error.message); return false; }
  const cli = a?.cliente_conta || (await db.from("pedidos").select("cliente").eq("bloqueio_id", b.id).eq("status", "aprovado").limit(1).maybeSingle()).data?.cliente;
  if (!cli) return true; // sem conta: o pedido de avaliação vai pelo WhatsApp (quadro "Falta pedir a avaliação no WhatsApp")
  if (await avaliacaoPausada(b.id)) return true; // cliente reclamou: não pede avaliação (Rodrigo 2026-11-20)
  const cup = await cupomDo(b.id, cli).catch(e => (console.error(e), null));
  await enviar([cli], "avaliar", { id: b.id, data: b.data, horario: b.horario, lancha, cup }, "/login/?avaliar=1").catch(e => console.error(e));
  const { data: c } = await db.from("clientes").select("nome").eq("user_id", cli).maybeSingle();
  await mandarEmail(cli, "avaliar", { b, a, lancha, cup, data: dataBR(b.data), nomes: { [cli]: c?.nome || a?.cliente || "" } }).catch(e => console.error(e));
  return true;
}

// aviso ao cliente 1 hora antes do início (hora_ini combinada, senão o início do horário padrão)
const INI: Record<string, number> = { manha: 10, tarde: 14, dia: 10, noite: 22 }; // noite sem hora digitada = 22h, o padrão da virada desde 20/12 (antes ficava sem lembrete nenhum)
async function inicios() {
  const agora = new Date(Date.now() - 3 * 3600 * 1000), hoje = agora.toISOString().slice(0, 10), hora = agora.getUTCHours() + agora.getUTCMinutes() / 60;
  const { data: bs, error } = await db.from("bloqueios").select("id, lancha, data, horario, anotacoes(origem, cliente, cliente_conta, telefone, embarque, hora_ini, hora_fim, valor, sinal), realizados(aconteceu), inicio_avisos(bloqueio_id)").eq("data", hoje);
  if (error) { console.error("inicio", error.message); return 0; }
  const um = (x: any) => Array.isArray(x) ? x[0] : x;
  const prontos = (bs || []).filter(b => {
    const a = um(b.anotacoes);
    if (a && +a.valor > 0 && a.sinal !== null && a.sinal !== "" && +a.sinal === 0) return false; // pré-reserva (sinal zero): ainda não confirmado
    if (!a || !(a.cliente_conta || String(a.telefone || "").replace(/\D/g, "").length >= 8) || um(b.realizados) || um(b.inicio_avisos)) return false;
    const ini = a.hora_ini ? (([h, m]) => h + m / 60)(String(a.hora_ini).split(":").map(Number)) : INI[b.horario] ?? 99;
    return hora >= ini - 1 && hora < ini + 1; // a partir de 1 hora antes; se o aviso atrasar mais de 1 hora depois do início, não manda
  });
  if (!prontos.length) return 0;
  const { data: novos } = await db.from("inicio_avisos").upsert(prontos.map(b => ({ bloqueio_id: b.id })), { onConflict: "bloqueio_id", ignoreDuplicates: true }).select("bloqueio_id");
  const ok = new Set((novos || []).map(n => n.bloqueio_id));
  const adms = ((await db.from("admins").select("user_id")).data || []).map(x => x.user_id);
  let n = 0;
  for (const b of prontos.filter(b => ok.has(b.id))) {
    const a = um(b.anotacoes), lancha = (await db.from("lanchas").select("nome").eq("slug", b.lancha).maybeSingle()).data?.nome || b.lancha;
    const { data: ds } = await db.from("donos").select("user_id").eq("lancha", b.lancha);
    const { data: pd } = await db.from("perfis").select("nome, telefone").in("user_id", (ds || []).map(d => d.user_id).concat(["00000000-0000-0000-0000-000000000000"]));
    const donos = (pd || []).filter(x => x.nome).map(x => x.nome + (x.telefone ? ` · WhatsApp ${x.telefone}` : ""));
    const hora = a.hora_ini ? String(a.hora_ini).replace(/^0/, "").replace(":00", "h").replace(":", "h") : `${INI[b.horario]}h`;
    if (!a.cliente_conta) {
      // cliente sem conta da Búzios Lanchas: o aviso sai sozinho pelo WhatsApp oficial (painel-worker da VPS; se falhar, ele passa para o Lucas/Diretor),
      // então o administrador não recebe mais e-mail nem push pedindo para mandar (Rodrigo 2026-11-21)
      if (a.origem === "buzios") continue;
      // de fora: avisa os donos para mandar a mensagem pronta no WhatsApp
      const alvo = (ds || []).map(d => d.user_id);
      n += await enviar(alvo, "avisarCli", { id: b.id, lancha, hora, cliente: a.cliente || "" }, `/login/?avisar=${b.id}`);
      const { data: ns } = await db.from("perfis").select("user_id, nome").in("user_id", alvo.concat(["00000000-0000-0000-0000-000000000000"]));
      for (const u of alvo) await mandarEmail(u, "avisarCli", { b, a, lancha, data: dataBR(b.data), embarque: a.embarque || "", cliente: a.cliente || "", nomes: Object.fromEntries((ns || []).map(x => [x.user_id, x.nome])) }).catch(e => console.error(e));
      continue;
    }
    const { data: c } = await db.from("clientes").select("nome").eq("user_id", a.cliente_conta).maybeSingle();
    n += await enviar([a.cliente_conta], "inicio", { id: b.id, lancha, hora, embarque: a.embarque || "" }, "/login/");
    await mandarEmail(a.cliente_conta, "inicio", { b, a, lancha, data: dataBR(b.data), embarque: a.embarque || "", donos, buzios: a.origem === "buzios", nomes: { [a.cliente_conta]: c?.nome || a.cliente || "" } }).catch(e => console.error(e));
  }
  return n;
}

// lembrete ao dono no app ~2h antes do passeio da Búzios Lanchas (Rodrigo 2026-11-21): o WhatsApp sai pela VPS (aviso-dono-dia); aqui é o push do app,
// para "apitar" no celular de quem tem o app. Só passeio com sinal pago, sem revenda, fora a Miss Bardot (lancha da Búzios). Passeio antes das 9h: a partir das 7h.
// Uma vez por passeio (tabela dono_inicio_avisos). Depois que o passeio começou, não manda mais.
const telLeg = (t: string) => { const r = String(t || "").trim(), d = r.replace(/\D/g, ""); if (d.length < 8) return ""; const fora = r.startsWith("+") && !r.startsWith("+55");
  const br = fora ? "" : d.startsWith("55") && (d.length === 12 || d.length === 13) ? d.slice(2) : (d.length === 10 || d.length === 11) ? d : "";
  return br ? `(${br.slice(0, 2)}) ${br.slice(2, br.length - 4)}-${br.slice(-4)}` : `+${d}`; };
async function donoInicios() {
  const agora = new Date(Date.now() - 3 * 3600 * 1000), hoje = agora.toISOString().slice(0, 10), hora = agora.getUTCHours() + agora.getUTCMinutes() / 60;
  const { data: bs, error } = await db.from("bloqueios").select("id, lancha, data, horario, revenda, anotacoes(origem, cliente, telefone, embarque, hora_ini, valor, sinal), realizados(aconteceu), dono_inicio_avisos(bloqueio_id)").eq("data", hoje);
  if (error) { console.error("dono_inicio", error.message); return 0; }
  const um = (x: any) => Array.isArray(x) ? x[0] : x;
  const prontos = (bs || []).filter(b => {
    const a = um(b.anotacoes);
    if (!a || a.origem !== "buzios" || b.lancha === "miss-bardot" || b.revenda || !(+a.sinal > 0) || um(b.realizados) || um(b.dono_inicio_avisos)) return false;
    const ini = a.hora_ini ? (([h, m]) => h + m / 60)(String(a.hora_ini).split(":").map(Number)) : INI[b.horario] ?? 99;
    return hora >= Math.max(ini - 2, 7) && hora < ini;
  });
  if (!prontos.length) return 0;
  const { data: novos } = await db.from("dono_inicio_avisos").upsert(prontos.map(b => ({ bloqueio_id: b.id })), { onConflict: "bloqueio_id", ignoreDuplicates: true }).select("bloqueio_id");
  const ok = new Set((novos || []).map(n => n.bloqueio_id));
  const brl = (v: number) => "R$ " + v.toLocaleString("pt-BR", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
  let n = 0;
  for (const b of prontos.filter(b => ok.has(b.id))) {
    const a = um(b.anotacoes), lancha = (await db.from("lanchas").select("nome").eq("slug", b.lancha).maybeSingle()).data?.nome || b.lancha;
    const { data: ds } = await db.from("donos").select("user_id").eq("lancha", b.lancha);
    const hora = a.hora_ini ? String(a.hora_ini).slice(0, 5).replace(/^0/, "").replace(":00", "h").replace(":", "h") : `${INI[b.horario]}h`;
    const resto = +a.valor > 0 && +a.sinal > 0 && +a.valor - +a.sinal > 0 ? brl(+a.valor - +a.sinal) : "";
    n += await enviar((ds || []).map(d => d.user_id), "dono_inicio", { id: b.id, lancha, hora, cliente: a.cliente || "", tel: telLeg(a.telefone), embarque: a.embarque || "", resto }, "/login/");
  }
  return n;
}

// fotógrafo do passeio (Rodrigo 2026-12-09): depois do sinal pago (pedido aprovado, passeio na agenda), o fotógrafo recebe no app e por e-mail
// data, horário, embarque (embarca e desembarca junto) e o nome e WhatsApp do cliente; o cliente recebe o contato do fotógrafo.
// Também avisa o fotógrafo se mudar data/horário/embarque, na véspera (18h-22h) e ~2 h antes. Tabela foto_avisos (uma vez cada).
async function fotoAvisos() {
  const agora = new Date(Date.now() - 3 * 3600 * 1000), hoje = agora.toISOString().slice(0, 10), hora = agora.getUTCHours() + agora.getUTCMinutes() / 60;
  const amanha = new Date(agora.getTime() + 864e5).toISOString().slice(0, 10), ate = new Date(agora.getTime() + 400 * 864e5).toISOString().slice(0, 10);
  const { data: ps, error } = await db.from("pedidos").select("id, cliente, lancha, data, horario, hora_ini, hora_fim, pessoas, embarque, bloqueio_id, motivo, fotografo, foto_uso")
    .eq("status", "aprovado").not("fotografo", "is", null).not("bloqueio_id", "is", null).gte("data", hoje).lte("data", ate).limit(200);
  if (error) { if (!/fotografo/.test(error.message)) console.error("foto_avisos", error.message); return 0; }
  const L = (ps || []).filter(p => p.motivo !== "credito");
  if (!L.length) return 0;
  const { data: ja } = await db.from("foto_avisos").select("pedido_id, quem, tipo, assinatura").in("pedido_id", L.map(p => p.id));
  const feito = new Map((ja || []).map(x => [`${x.pedido_id}|${x.quem}|${x.tipo}`, x.assinatura || ""]));
  const acordado = hora >= 7 && hora < 23;
  const zap = criarWa(db);
  const waLog = (o: string) => (r: string) => { if (r !== "ok") console.log("wa_foto", o, r); };
  let n = 0;
  for (const p of L) {
    const { data: a } = await db.from("anotacoes").select("cliente, telefone, pessoas, embarque, hora_ini, hora_fim").eq("bloqueio_id", p.bloqueio_id).maybeSingle();
    const { data: f } = await db.from("fotografos").select("user_id, nome, whatsapp, instagram, empresa").eq("id", p.fotografo).maybeSingle();
    if (!f) continue;
    const b = { id: p.bloqueio_id, data: p.data, horario: p.horario };
    const an = { hora_ini: a?.hora_ini || p.hora_ini, hora_fim: a?.hora_fim || p.hora_fim };
    const embarque = a?.embarque || p.embarque || "";
    const ass = [p.data, p.horario, an.hora_ini || "", an.hora_fim || "", embarque].join("|");
    const lancha = (await db.from("lanchas").select("nome").eq("slug", p.lancha).maybeSingle()).data?.nome || p.lancha;
    const cl = (await db.from("clientes").select("nome, whatsapp").eq("user_id", p.cliente).maybeSingle()).data;
    const cliente = String(a?.cliente || cl?.nome || "").trim(), tel = String(a?.telefone || cl?.whatsapp || "").trim();
    const hor = { pt: horario(b, an, "pt"), en: horario(b, an, "en"), es: horario(b, an, "es") };
    const hIni = an.hora_ini ? (([h, m]) => h + (m || 0) / 60)(String(an.hora_ini).split(":").map(Number)) : INI[p.horario] ?? 99;
    const k = (q: string, t: string) => `${p.id}|${q}|${t}`;
    // grava antes de mandar (rodadas podem se sobrepor): só manda quem conseguiu gravar
    const marca = async (quem: string, tipo: string, assinatura: string | null) => {
      const { data: ok } = await db.from("foto_avisos").upsert({ pedido_id: p.id, quem, tipo, assinatura, em: new Date().toISOString() }, { onConflict: "pedido_id,quem,tipo", ignoreDuplicates: true }).select("tipo");
      return !!ok?.length;
    };
    // WhatsApp do fotógrafo: o número confirmado da conta; se não tiver, o do perfil
    const fTel = (await db.from("clientes").select("whatsapp").eq("user_id", f.user_id).maybeSingle()).data?.whatsapp || f.whatsapp;
    const fNome = f.empresa ? String(f.nome || "").trim() : primeiroNome(f.nome);
    const emb = embarque || "a confirmar";
    const dados = { b, a: an, lancha, data: dataBR(p.data), embarque, mapa: MAPA[embarque] || "", pessoas: a?.pessoas || p.pessoas || "", cliente, tel: telLeg(tel) || tel, uso: p.foto_uso, emp: !!f.empresa, nomes: { [f.user_id]: f.nome } };
    const push = { id: `foto-${p.id}`, lancha, data: p.data, hor, embarque, cliente, uso: p.foto_uso };
    if (acordado && !feito.has(k("f", "conf"))) {
      if (await marca("f", "conf", ass)) {
        n += await enviar([f.user_id], "foto_conf", push, "/login/").catch(e => (console.error("foto push", e), 0));
        await mandarEmail(f.user_id, "foto_conf", dados).catch(e => console.error("foto email", e));
        await zap.enviar(fTel, "foto_passeio_confirmado", "pt", [fNome, lancha, dataBR(p.data), hor.pt, emb]).then(waLog("conf")).catch(e => console.error("wa_foto", e));
      }
    } else if (acordado && feito.get(k("f", "conf")) !== ass) {
      const { data: up } = await db.from("foto_avisos").update({ assinatura: ass, em: new Date().toISOString() }).eq("pedido_id", p.id).eq("quem", "f").eq("tipo", "conf").eq("assinatura", feito.get(k("f", "conf")) || "").select("tipo");
      if (up?.length) {
        n += await enviar([f.user_id], "foto_alt", push, "/login/").catch(e => (console.error("foto push", e), 0));
        await mandarEmail(f.user_id, "foto_alt", dados).catch(e => console.error("foto email", e));
        await zap.enviar(fTel, "foto_passeio_alterado", "pt", [fNome, lancha, dataBR(p.data), hor.pt, emb]).then(waLog("alt")).catch(e => console.error("wa_foto", e));
      }
    }
    if (p.data === amanha && hora >= 18 && hora < 22 && !feito.has(k("f", "vespera")) && await marca("f", "vespera", null)) {
      // empresa que ainda não escolheu quem da equipe vai: lembrete no mesmo aviso (Rodrigo 2026-12-09)
      const falta = !!f.empresa && !(await db.from("foto_quem").select("pedido_id").eq("pedido_id", p.id).maybeSingle()).data;
      Object.assign(push, { falta }); Object.assign(dados, { falta });
      n += await enviar([f.user_id], "foto_vespera", push, "/login/").catch(e => (console.error("foto push", e), 0));
      await mandarEmail(f.user_id, "foto_vespera", dados).catch(e => console.error("foto email", e));
      await zap.enviar(fTel, "foto_passeio_amanha", "pt", [fNome, lancha, hor.pt, emb]).then(waLog("vespera")).catch(e => console.error("wa_foto", e));
      if (falta) await zap.enviar(fTel, "foto_escolher_equipe", "pt", [fNome, lancha, hor.pt]).then(waLog("equipe")).catch(e => console.error("wa_foto", e));
    }
    if (p.data === hoje && hora >= Math.max(hIni - 2, 7) && hora < hIni && !feito.has(k("f", "inicio")) && await marca("f", "inicio", null))
      n += await enviar([f.user_id], "foto_inicio", push, "/login/").catch(e => (console.error("foto push", e), 0));
    // cliente: contato do fotógrafo, uma vez
    if (acordado && p.cliente && !feito.has(k("c", "conf")) && await marca("c", "conf", null)) {
      const wa = telLeg(String(f.whatsapp || "")) || String(f.whatsapp || "");
      n += await enviar([p.cliente], "foto_cli", { id: `fotocli-${p.id}`, lancha, foto: f.nome, wa, emp: !!f.empresa }, "/login/").catch(e => (console.error("foto push cli", e), 0));
      await mandarEmail(p.cliente, "foto_cli", { b, a: an, lancha, data: dataBR(p.data), foto: f.nome, wa, ig: f.instagram || "", emp: !!f.empresa }).catch(e => console.error("foto email cli", e));
      const to = waNum(tel);
      if (to) {
        const lg = langCli((await db.auth.admin.getUserById(p.cliente)).data?.user?.user_metadata?.lang, to);
        const ola = primeiroNome(cliente) || ({ pt: "tudo bem", en: "there", es: "cliente" } as Record<string, string>)[lg];
        await zap.enviar(to, "foto_contato_cliente", lg, [ola, lancha, dataBR(p.data), f.nome, wa || "-"]).then(waLog("cli")).catch(e => console.error("wa_foto", e));
      }
    }
  }
  return n;
}
// bebidas do mercado parceiro (Rodrigo 2026-12-18, Duo Market): depois do sinal pago, o mercado recebe no app, por e-mail e no WhatsApp
// a data, o horário, o embarque, o cliente, o marinheiro e o que levar; também se mudar, na véspera (18h-22h) e no dia (7h até o início).
// Se o passeio começou há 1 h e a entrega não foi marcada: lembra o mercado e avisa o administrador. O cliente recebe o contato do mercado.
// Tabela mercado_avisos (uma vez cada).
// Rodrigo 18/12: a lista de itens que chega ao mercado (WhatsApp do dono e do delivery, e-mail, app) tem que ser completa e sem dúvida:
// por categoria, nome + detalhe, quantidade em unidades (com os packs) e fruta em kg (qtd = blocos de 500 g). Nada é cortado.
const MERC_ORD = ["cerveja", "espumante", "vinho_branco", "vinho_rose", "vinho", "gin", "vodka", "whisky", "cachaca", "licor", "destilado", "sem_alcool", "fruta", "carne", "petisco", "outro"];
const MERC_W: Record<string, { un: string; pk: string; pks: string; de: string }> = { pt: { un: "un.", pk: "pack", pks: "packs", de: "de" }, en: { un: "pcs", pk: "pack", pks: "packs", de: "of" }, es: { un: "un.", pk: "pack", pks: "packs", de: "de" } };
const mercKg = (n: number, l = "pt") => n % 2 ? (n > 1 ? String(n / 2).replace(".", l === "en" ? "." : ",") + " kg" : "500 g") : (n / 2) + " kg";
function mercLista(L: any, l = "pt"): string[] {
  const w = MERC_W[l] || MERC_W.pt, o = (c: string) => { const i = MERC_ORD.indexOf(c || "outro"); return i < 0 ? 99 : i; };
  return (Array.isArray(L) ? [...L] : []).sort((a: any, b: any) => o(a.categoria) - o(b.categoria) || String(a.nome).localeCompare(String(b.nome), "pt-BR")).map((x: any) => {
    const q = Number(x.qtd) || 1, pc = Number(x.pacote) || 1, nm = `${String(x.nome || "").trim()}${x.detalhe ? ` (${String(x.detalhe).trim()})` : ""}`;
    if (x.categoria === "fruta") return `${mercKg(q, l)} ${nm}`;
    const pk = pc > 1 ? ` = ${q / pc} ${q / pc > 1 ? w.pks : w.pk} ${w.de} ${pc}` : "";
    return `${q} ${w.un} ${nm}${pk}`;
  });
}
const mercItens = (L: any, l = "pt") => mercLista(L, l).join("; ");
const reais = (v: number) => "R$ " + (Math.round(v * 100) / 100).toLocaleString("pt-BR", { minimumFractionDigits: v % 1 ? 2 : 0, maximumFractionDigits: 2 });
async function mercAvisos() {
  const agora = new Date(Date.now() - 3 * 3600 * 1000), hoje = agora.toISOString().slice(0, 10), hora = agora.getUTCHours() + agora.getUTCMinutes() / 60;
  const amanha = new Date(agora.getTime() + 864e5).toISOString().slice(0, 10), ontem = new Date(agora.getTime() - 864e5).toISOString().slice(0, 10), ate = new Date(agora.getTime() + 400 * 864e5).toISOString().slice(0, 10);
  const { data: ps, error } = await db.from("pedidos").select("id, cliente, lancha, data, horario, hora_ini, hora_fim, pessoas, embarque, bloqueio_id, motivo, mercado, mercado_itens, mercado_neto, mercado_entregue_em")
    .eq("status", "aprovado").not("mercado", "is", null).not("bloqueio_id", "is", null).gte("data", ontem).lte("data", ate).limit(300);
  if (error) { if (!/mercado/.test(error.message)) console.error("merc_avisos", error.message); return 0; }
  const L = (ps || []).filter(p => p.motivo !== "credito");
  if (!L.length) return 0;
  const { data: ja } = await db.from("mercado_avisos").select("pedido_id, quem, tipo, assinatura").in("pedido_id", L.map(p => p.id));
  const feito = new Map((ja || []).map(x => [`${x.pedido_id}|${x.quem}|${x.tipo}`, x.assinatura || ""]));
  const acordado = hora >= 7 && hora < 23;
  const zap = criarWa(db);
  const waLog = (o: string) => (r: string) => { if (r !== "ok") console.log("wa_merc", o, r); };
  let n = 0, adms: string[] | null = null;
  for (const p of L) {
    const { data: a } = await db.from("anotacoes").select("cliente, telefone, pessoas, embarque, hora_ini, hora_fim, marinheiro").eq("bloqueio_id", p.bloqueio_id).maybeSingle();
    const { data: m } = await db.from("mercados").select("id, user_id, nome, whatsapp, whatsapp_entrega, instagram").eq("id", p.mercado).maybeSingle();
    if (!m) continue;
    const b = { id: p.bloqueio_id, data: p.data, horario: p.horario };
    const an = { hora_ini: a?.hora_ini || p.hora_ini, hora_fim: a?.hora_fim || p.hora_fim };
    const embarque = a?.embarque || p.embarque || "";
    const ass = [p.data, p.horario, an.hora_ini || "", an.hora_fim || "", embarque, JSON.stringify((p.mercado_itens || []).map((x: any) => [x.id, x.qtd]))].join("|");
    const lancha = (await db.from("lanchas").select("nome").eq("slug", p.lancha).maybeSingle()).data?.nome || p.lancha;
    const cl = (await db.from("clientes").select("nome, whatsapp").eq("user_id", p.cliente).maybeSingle()).data;
    const cliente = String(a?.cliente || cl?.nome || "").trim(), tel = String(a?.telefone || cl?.whatsapp || "").trim();
    let mar = "";
    if (a?.marinheiro) {
      const mx = (await db.from("marinheiros").select("nome, telefone").eq("user_id", a.marinheiro).eq("lancha", p.lancha).maybeSingle()).data
        || (await db.from("freelancers").select("nome, telefone").eq("user_id", a.marinheiro).maybeSingle()).data;
      if (mx) mar = [mx.nome, telLeg(String(mx.telefone || "")) || mx.telefone].filter(Boolean).join(" · ");
    }
    const hor = { pt: horario(b, an, "pt"), en: horario(b, an, "en"), es: horario(b, an, "es") };
    const hIni = an.hora_ini ? (([h, mm]) => h + (mm || 0) / 60)(String(an.hora_ini).split(":").map(Number)) : INI[p.horario] ?? 10;
    // Rodrigo 18/12: o mercado vê a hora de entregar (15 min antes do passeio) em destaque
    const ateM = Math.round(hIni * 60) - 15, ate = `${Math.floor(ateM / 60)}h${String(ateM % 60).padStart(2, "0")}`;
    const itens = mercItens(p.mercado_itens) || "-", pessoas = a?.pessoas || p.pessoas || "", neto = reais(+p.mercado_neto || 0);
    const k = (q: string, t: string) => `${p.id}|${q}|${t}`;
    const marca = async (quem: string, tipo: string, assinatura: string | null) => {
      const { data: ok } = await db.from("mercado_avisos").upsert({ pedido_id: p.id, quem, tipo, assinatura, em: new Date().toISOString() }, { onConflict: "pedido_id,quem,tipo", ignoreDuplicates: true }).select("tipo");
      return !!ok?.length;
    };
    // WhatsApp: dono do mercado (número da conta, ex.: Thiago) + delivery do mercado (whatsapp_entrega; sem ele, o da loja). Sem repetir número (Rodrigo 18/12)
    const dono = (await db.from("clientes").select("whatsapp").eq("user_id", m.user_id).maybeSingle()).data?.whatsapp;
    const mTels = [...new Map([dono, m.whatsapp_entrega || m.whatsapp].map(x => [waNum(String(x || "")), x] as [string, any]).filter(([w]) => w)).values()];
    // Rodrigo 18/12: lista completa, numerada, nunca cortada. Cabe na mensagem da entrega? vai nela. Não cabe? vai o que couber (item inteiro)
    // e o resto em "merc_entrega_itens", em sequência. Sem esse modelo aprovado, a mensagem não leva lista parcial: manda conferir no app.
    const waMerc = async (modelo: string, base: string[], o: string) => {
      const nums = mercLista(p.mercado_itens).map((x, i) => `${i + 1}) ${x}`), qt = `${nums.length} ${nums.length === 1 ? "item" : "itens"}`;
      const cabe = (pars: string[], nome = modelo) => zap.tamanho(nome, "pt_BR", pars) <= 1000;
      const msgs: [string, string[]][] = [];
      if (cabe([...base, `${qt}: ${nums.join("; ")}`])) msgs.push([modelo, [...base, `${qt}: ${nums.join("; ")}`]]);
      else {
        const partes: string[][] = [];
        let i = 0;
        const enche = (pre: (s: string) => string[], nome: string) => { const g: string[] = []; while (i < nums.length && cabe(pre([...g, nums[i]].join("; ")), nome)) g.push(nums[i++]); if (!g.length && i < nums.length) g.push(nums[i++]); return g; };
        partes.push(enche(x => [...base, `${qt}, a lista continua na próxima mensagem: ${x}`], modelo));
        while (i < nums.length) partes.push(enche(x => [lancha, dataBR(p.data), "parte 99 de 99", x], "merc_entrega_itens"));
        const ok = await zap.aprovado("merc_entrega_itens", "pt_BR").catch(() => false);
        if (!ok) msgs.push([modelo, [...base, `${qt}. A lista completa está no app da Búzios Lanchas, em Pedidos`]]);
        else {
          msgs.push([modelo, [...base, `${qt}, a lista continua na próxima mensagem: ${partes[0].join("; ")}`]]);
          partes.slice(1).forEach((g, j) => msgs.push(["merc_entrega_itens", [lancha, dataBR(p.data), `parte ${j + 2} de ${partes.length}`, g.join("; ")]]));
        }
      }
      // por número, em ordem (a continuação chega depois da principal)
      await Promise.all(mTels.map(async t => { for (const [nome, pars] of msgs) { const r = await zap.enviar(t, nome, "pt", pars, undefined, 1000).catch(e => (console.error("wa_merc", e), "falhou")); waLog(o)(r); if (r !== "ok") break; } }));
    };
    const mNome = String(m.nome || "").trim(), emb = embarque || "a confirmar";
    const waPars = () => [mNome, lancha, dataBR(p.data), `${ate} · passeio ${hor.pt}`, [emb, MAPA[embarque] || ""].filter(Boolean).join(", "), [cliente || "-", telLeg(tel) || tel].filter(Boolean).join(", "), mar || "a confirmar"];
    const dados: any = { b, a: an, lancha, data: dataBR(p.data), embarque, mapa: MAPA[embarque] || "", pessoas, cliente, tel: telLeg(tel) || tel, mar, ate, itens, itensRaw: p.mercado_itens || [], neto, nomes: { [m.user_id]: m.nome } };
    const push: any = { id: `merc-${p.id}`, lancha, data: p.data, hor, ate, embarque, itens, neto };
    const futuro = p.data > hoje || (p.data === hoje && hora < hIni);
    if (futuro && acordado && !feito.has(k("m", "conf"))) {
      if (await marca("m", "conf", ass)) {
        n += await enviar([m.user_id], "merc_conf", push, "/login/").catch(e => (console.error("merc push", e), 0));
        await mandarEmail(m.user_id, "merc_conf", dados).catch(e => console.error("merc email", e));
        await waMerc("merc_entrega_nova2", waPars(), "conf");
      }
    } else if (futuro && acordado && feito.has(k("m", "conf")) && feito.get(k("m", "conf")) !== ass) {
      const { data: up } = await db.from("mercado_avisos").update({ assinatura: ass, em: new Date().toISOString() }).eq("pedido_id", p.id).eq("quem", "m").eq("tipo", "conf").eq("assinatura", feito.get(k("m", "conf")) || "").select("tipo");
      if (up?.length) {
        n += await enviar([m.user_id], "merc_alt", push, "/login/").catch(e => (console.error("merc push", e), 0));
        await mandarEmail(m.user_id, "merc_alt", dados).catch(e => console.error("merc email", e));
        await waMerc("merc_entrega_mudou2", waPars(), "alt");
      }
    }
    if (p.data === amanha && hora >= 18 && hora < 22 && !feito.has(k("m", "vespera")) && await marca("m", "vespera", null)) {
      n += await enviar([m.user_id], "merc_vespera", push, "/login/").catch(e => (console.error("merc push", e), 0));
      await mandarEmail(m.user_id, "merc_vespera", dados).catch(e => console.error("merc email", e));
      await waMerc("merc_entrega_lembrete2", waPars(), "vespera");
    }
    if (p.data === hoje && hora >= 7 && hora < hIni && !p.mercado_entregue_em && !feito.has(k("m", "hoje")) && await marca("m", "hoje", null))
      n += await enviar([m.user_id], "merc_hoje", push, "/login/").catch(e => (console.error("merc push", e), 0));
    // passou 1 h do início sem marcar entregue: lembra o mercado e avisa o administrador (uma vez)
    const passou = p.data < hoje || (p.data === hoje && hora >= hIni + 1);
    if (passou && acordado && !p.mercado_entregue_em && !feito.has(k("a", "falta")) && await marca("a", "falta", null)) {
      n += await enviar([m.user_id], "merc_falta", push, "/login/").catch(e => (console.error("merc push", e), 0));
      adms ||= ((await db.from("admins").select("user_id")).data || []).map((x: any) => x.user_id);
      n += await enviar(adms, "merc_adm", { id: `mercadm-${p.id}`, lancha, data: p.data, merc: mNome }, "/login/").catch(e => (console.error("merc push adm", e), 0));
    }
    // cliente: contato do mercado, uma vez (só antes do passeio)
    if (futuro && acordado && p.cliente && !feito.has(k("c", "conf")) && await marca("c", "conf", null)) {
      const wa = telLeg(String(m.whatsapp || "")) || String(m.whatsapp || "");
      n += await enviar([p.cliente], "merc_cli", { id: `merccli-${p.id}`, lancha, merc: mNome, wa }, "/login/").catch(e => (console.error("merc push cli", e), 0));
      await mandarEmail(p.cliente, "merc_cli", { b, a: an, lancha, data: dataBR(p.data), merc: mNome, wa, itens, itensRaw: p.mercado_itens || [] }).catch(e => console.error("merc email cli", e));
      const to = waNum(tel);
      if (to) {
        const lg = langCli((await db.auth.admin.getUserById(p.cliente)).data?.user?.user_metadata?.lang, to);
        const ola = primeiroNome(cliente) || ({ pt: "tudo bem", en: "there", es: "cliente" } as Record<string, string>)[lg];
        await zap.enviar(to, "merc_contato_cliente5", lg, [ola, mNome, lancha, dataBR(p.data), embarque || ({ pt: "a confirmar", en: "to be confirmed", es: "a confirmar" } as Record<string, string>)[lg] || "-", wa || "-"]).then(waLog("cli")).catch(e => console.error("wa_merc", e));
      }
    }
    // cliente (Rodrigo 19/12: "os clientes são meio esquecidos"): véspera à noite e ~2 h antes, lembra de chegar 15 min antes para receber o pedido
    const cliLembra = async (tipo: "amanha" | "hoje") => {
      n += await enviar([p.cliente], tipo === "amanha" ? "merc_cli_amanha" : "merc_cli_hoje", { id: `merccli${tipo}-${p.id}`, merc: mNome, embarque, ate }, "/login/").catch(e => (console.error("merc push cli", e), 0));
      const to = waNum(tel); if (!to) return;
      const lg = langCli((await db.auth.admin.getUserById(p.cliente)).data?.user?.user_metadata?.lang, to);
      const ola = primeiroNome(cliente) || ({ pt: "tudo bem", en: "there", es: "cliente" } as Record<string, string>)[lg];
      const emb = embarque || ({ pt: "a confirmar", en: "to be confirmed", es: "a confirmar" } as Record<string, string>)[lg] || "-";
      const pars = tipo === "amanha" ? [ola, lancha, mNome, emb, ate] : [ola, mNome, emb, ate];
      await zap.enviar(to, tipo === "amanha" ? "merc_cliente_amanha" : "merc_cliente_hoje", lg, pars).then(waLog("cli")).catch(e => console.error("wa_merc", e));
    };
    if (acordado && p.cliente && p.data === amanha && hora >= 18 && hora < 21.5 && !feito.has(k("c", "vespera")) && await marca("c", "vespera", null)) await cliLembra("amanha");
    if (acordado && p.cliente && p.data === hoje && hora >= hIni - 2.5 && hora < hIni - 0.25 && !feito.has(k("c", "hoje")) && await marca("c", "hoje", null)) await cliLembra("hoje");
  }
  return n;
}
// barman do passeio (Rodrigo 2026-12-16): depois do sinal pago, a empresa de barman recebe no app, por e-mail e no WhatsApp a data, o horário,
// o embarque, as pessoas, o cliente e o que levar (itens do cardápio ou "só o serviço"). Também avisa se mudar, na véspera (18h-22h, com
// lembrete de escolher quem da equipe vai) e ~2 h antes. O cliente recebe o contato da empresa. Tabela barman_avisos (uma vez cada).
const barItens = (L: any) => (Array.isArray(L) ? L : []).map((x: any) => `${Number(x.qtd) || 1}x ${x.nome}${x.detalhe ? ` (${x.detalhe})` : ""}`).join(", ");
// tradução do que a empresa de barman escreve (Rodrigo 25/12/2026): nome do drink, sabores e "o que vem no kit" aparecem
// em inglês e espanhol no site. Texto novo sem tradução é traduzido aqui (tradutor público do Google, igual ao traduzir)
// e guardado em textos_traduzidos; sem tradução o site mostra o português.
async function barTraduz() {
  const { data: L, error } = await db.rpc("textos_barman_sem_traducao");
  if (error) { console.error("bar_traduz", error.message); return 0; }
  const tr = async (q: string, to: string) => {
    const r = await fetch(`https://translate.googleapis.com/translate_a/single?client=gtx&sl=pt&tl=${to}&dt=t&q=${encodeURIComponent(q)}`);
    if (!r.ok) throw new Error("google " + r.status);
    const j = await r.json();
    return String((j?.[0] || []).map((x: any) => x?.[0] || "").join("")).trim();
  };
  let n = 0;
  for (const t of (Array.isArray(L) ? L : []).map(String).filter(x => x && x.length <= 300).slice(0, 30)) {
    const [en, es] = await Promise.all([tr(t, "en"), tr(t, "es")]).catch(e => (console.error("bar_traduz", e?.message || e), ["", ""]));
    if (!en || !es) continue;
    const { error: e2 } = await db.from("textos_traduzidos").upsert({ pt: t, en, es, auto: true, em: new Date().toISOString() }, { onConflict: "pt" });
    if (e2) console.error("bar_traduz grava", e2.message); else n++;
  }
  return n;
}
async function barAvisos() {
  const agora = new Date(Date.now() - 3 * 3600 * 1000), hoje = agora.toISOString().slice(0, 10), hora = agora.getUTCHours() + agora.getUTCMinutes() / 60;
  const amanha = new Date(agora.getTime() + 864e5).toISOString().slice(0, 10), ate = new Date(agora.getTime() + 400 * 864e5).toISOString().slice(0, 10);
  const { data: ps, error } = await db.from("pedidos").select("id, cliente, lancha, data, horario, hora_ini, hora_fim, pessoas, embarque, bloqueio_id, motivo, barman, barman_itens")
    .eq("status", "aprovado").not("barman", "is", null).not("bloqueio_id", "is", null).gte("data", hoje).lte("data", ate).limit(200);
  if (error) { if (!/barman/.test(error.message)) console.error("bar_avisos", error.message); return 0; }
  const L = (ps || []).filter(p => p.motivo !== "credito");
  if (!L.length) return 0;
  const { data: ja } = await db.from("barman_avisos").select("pedido_id, quem, tipo, assinatura").in("pedido_id", L.map(p => p.id));
  const feito = new Map((ja || []).map(x => [`${x.pedido_id}|${x.quem}|${x.tipo}`, x.assinatura || ""]));
  const acordado = hora >= 7 && hora < 23;
  const zap = criarWa(db);
  const waLog = (o: string) => (r: string) => { if (r !== "ok") console.log("wa_bar", o, r); };
  let n = 0;
  for (const p of L) {
    const { data: a } = await db.from("anotacoes").select("cliente, telefone, pessoas, embarque, hora_ini, hora_fim").eq("bloqueio_id", p.bloqueio_id).maybeSingle();
    const { data: f } = await db.from("barmans").select("id, user_id, nome, whatsapp, instagram").eq("id", p.barman).maybeSingle();
    if (!f) continue;
    const b = { id: p.bloqueio_id, data: p.data, horario: p.horario };
    const an = { hora_ini: a?.hora_ini || p.hora_ini, hora_fim: a?.hora_fim || p.hora_fim };
    const embarque = a?.embarque || p.embarque || "";
    const ass = [p.data, p.horario, an.hora_ini || "", an.hora_fim || "", embarque].join("|");
    const lancha = (await db.from("lanchas").select("nome").eq("slug", p.lancha).maybeSingle()).data?.nome || p.lancha;
    const cl = (await db.from("clientes").select("nome, whatsapp").eq("user_id", p.cliente).maybeSingle()).data;
    const cliente = String(a?.cliente || cl?.nome || "").trim(), tel = String(a?.telefone || cl?.whatsapp || "").trim();
    const hor = { pt: horario(b, an, "pt"), en: horario(b, an, "en"), es: horario(b, an, "es") };
    const hIni = an.hora_ini ? (([h, m]) => h + (m || 0) / 60)(String(an.hora_ini).split(":").map(Number)) : INI[p.horario] ?? 99;
    const itens = barItens(p.barman_itens), pessoas = a?.pessoas || p.pessoas || "";
    const k = (q: string, t: string) => `${p.id}|${q}|${t}`;
    const marca = async (quem: string, tipo: string, assinatura: string | null) => {
      const { data: ok } = await db.from("barman_avisos").upsert({ pedido_id: p.id, quem, tipo, assinatura, em: new Date().toISOString() }, { onConflict: "pedido_id,quem,tipo", ignoreDuplicates: true }).select("tipo");
      return !!ok?.length;
    };
    const fTel = (await db.from("clientes").select("whatsapp").eq("user_id", f.user_id).maybeSingle()).data?.whatsapp || f.whatsapp;
    const fNome = String(f.nome || "").trim();
    const emb = embarque || "a confirmar", levar = itens || "só o serviço, o cliente leva as bebidas";
    const dados: any = { b, a: an, lancha, data: dataBR(p.data), embarque, mapa: MAPA[embarque] || "", pessoas, cliente, tel: telLeg(tel) || tel, itens, nomes: { [f.user_id]: f.nome } };
    const push: any = { id: `bar-${p.id}`, lancha, data: p.data, hor, embarque, pessoas, itens };
    if (acordado && !feito.has(k("f", "conf"))) {
      if (await marca("f", "conf", ass)) {
        n += await enviar([f.user_id], "bar_conf", push, "/login/").catch(e => (console.error("bar push", e), 0));
        await mandarEmail(f.user_id, "bar_conf", dados).catch(e => console.error("bar email", e));
        await zap.enviar(fTel, "bar_passeio_confirmado", "pt", [fNome, lancha, dataBR(p.data), hor.pt, emb, String(pessoas || "-"), levar]).then(waLog("conf")).catch(e => console.error("wa_bar", e));
      }
    } else if (acordado && feito.get(k("f", "conf")) !== ass) {
      const { data: up } = await db.from("barman_avisos").update({ assinatura: ass, em: new Date().toISOString() }).eq("pedido_id", p.id).eq("quem", "f").eq("tipo", "conf").eq("assinatura", feito.get(k("f", "conf")) || "").select("tipo");
      if (up?.length) {
        n += await enviar([f.user_id], "bar_alt", push, "/login/").catch(e => (console.error("bar push", e), 0));
        await mandarEmail(f.user_id, "bar_alt", dados).catch(e => console.error("bar email", e));
        await zap.enviar(fTel, "bar_passeio_alterado", "pt", [fNome, lancha, dataBR(p.data), hor.pt, emb]).then(waLog("alt")).catch(e => console.error("wa_bar", e));
      }
    }
    if (p.data === amanha && hora >= 18 && hora < 22 && !feito.has(k("f", "vespera")) && await marca("f", "vespera", null)) {
      const falta = !(await db.from("barman_quem").select("pedido_id").eq("pedido_id", p.id).maybeSingle()).data;
      push.falta = falta; dados.falta = falta;
      n += await enviar([f.user_id], "bar_vespera", push, "/login/").catch(e => (console.error("bar push", e), 0));
      await mandarEmail(f.user_id, "bar_vespera", dados).catch(e => console.error("bar email", e));
      await zap.enviar(fTel, falta ? "bar_amanha_escolher" : "bar_passeio_amanha", "pt", [fNome, lancha, hor.pt, emb, levar]).then(waLog("vespera")).catch(e => console.error("wa_bar", e));
    }
    if (p.data === hoje && hora >= Math.max(hIni - 2, 7) && hora < hIni && !feito.has(k("f", "inicio")) && await marca("f", "inicio", null))
      n += await enviar([f.user_id], "bar_inicio", push, "/login/").catch(e => (console.error("bar push", e), 0));
    // cliente: contato da empresa, uma vez
    if (acordado && p.cliente && !feito.has(k("c", "conf")) && await marca("c", "conf", null)) {
      const wa = telLeg(String(f.whatsapp || "")) || String(f.whatsapp || "");
      n += await enviar([p.cliente], "bar_cli", { id: `barcli-${p.id}`, lancha, bar: f.nome, wa, itens }, "/login/").catch(e => (console.error("bar push cli", e), 0));
      await mandarEmail(p.cliente, "bar_cli", { b, a: an, lancha, data: dataBR(p.data), bar: f.nome, wa, ig: f.instagram || "", itens }).catch(e => console.error("bar email cli", e));
      const to = waNum(tel);
      if (to) {
        const lg = langCli((await db.auth.admin.getUserById(p.cliente)).data?.user?.user_metadata?.lang, to);
        const ola = primeiroNome(cliente) || ({ pt: "tudo bem", en: "there", es: "cliente" } as Record<string, string>)[lg];
        await zap.enviar(to, itens ? "bar_contato_cliente" : "bar_contato_cliente_sem", lg, [ola, lancha, dataBR(p.data), f.nome, wa || "-"]).then(waLog("cli")).catch(e => console.error("wa_bar", e));
      }
    }
  }
  return n;
}
// Búzios Jet Ski (Rodrigo 2026-12-23): WhatsApp para a empresa de cada jet ski reservado (pedido aprovado), mudado, cancelado e na véspera.
// O push "Jetski reservado" continua saindo na aprovação; aqui é o WhatsApp, que a empresa vê mesmo sem o app aberto. Marca em jetski_avisos (uma vez cada).
async function jetAvisos() {
  const agora = new Date(Date.now() - 3 * 3600 * 1000), hoje = agora.toISOString().slice(0, 10), hora = agora.getUTCHours() + agora.getUTCMinutes() / 60;
  if (hora < 7 || hora >= 23) return 0;
  const amanha = new Date(agora.getTime() + 864e5).toISOString().slice(0, 10), ate = new Date(agora.getTime() + 400 * 864e5).toISOString().slice(0, 10);
  const { data: emp, error: ee } = await db.from("jetski_empresa").select("nome, dono, whatsapp").eq("id", 1).maybeSingle();
  if (ee) { if (!/jetski_empresa/.test(ee.message)) console.error("jet_avisos", ee.message); return 0; }
  if (!emp?.dono) return 0;
  const tel = (await db.from("clientes").select("whatsapp").eq("user_id", emp.dono).maybeSingle()).data?.whatsapp || emp.whatsapp;
  const nomeE = String(emp.nome || "Búzios Jet Ski");
  const { data: ps, error } = await db.from("pedidos").select("id, lancha, data, horario, hora_ini, hora_fim, pessoas, embarque, bloqueio_id, motivo, jetski, jetski_min, jetski_ini, jetski_solo, jetski_qtd")
    .eq("status", "aprovado").not("jetski", "is", null).not("jetski_ini", "is", null).gte("data", hoje).lte("data", ate).limit(300);
  if (error) { console.error("jet_avisos", error.message); return 0; }
  const L = (ps || []).filter(p => p.motivo !== "credito" && p.jetski_min);
  const { data: ja } = await db.from("jetski_avisos").select("pedido_id, tipo, assinatura, info").gte("data", hoje);
  const feito = new Map((ja || []).map(x => [`${x.pedido_id}|${x.tipo}`, x]));
  const zap = criarWa(db);
  const log = (o: string) => (r: string) => { if (r !== "ok") console.log("wa_jet", o, r); };
  const hh = (x: number) => `${Math.floor(x / 60)}h${x % 60 ? String(x % 60).padStart(2, "0") : ""}`;
  const nomes = new Map<string, string>();
  const jNome = async (id: string) => { if (!nomes.has(id)) nomes.set(id, (await db.from("jetskis").select("nome").eq("id", id).maybeSingle()).data?.nome || "jet ski"); return nomes.get(id)!; };
  const marca = async (p: any, tipo: string, assinatura: string | null, info: string) => {
    const { data: ok } = await db.from("jetski_avisos").upsert({ pedido_id: p.id, tipo, assinatura, info, data: p.data, em: new Date().toISOString() }, { onConflict: "pedido_id,tipo", ignoreDuplicates: true }).select("tipo");
    return !!ok?.length;
  };
  const desmarca = (p: any, tipo: string) => db.from("jetski_avisos").delete().eq("pedido_id", p.id).eq("tipo", tipo);
  let n = 0;
  const ativos = new Set<number>();
  for (const p of L) {
    ativos.add(p.id);
    const { data: a } = await db.from("anotacoes").select("pessoas, embarque").eq("bloqueio_id", p.bloqueio_id).maybeSingle();
    const [h0, m0] = String(p.jetski_ini).split(":").map(Number), a0 = h0 * 60 + (m0 || 0);
    /* Rodrigo 2026-12-25: a empresa leva os que estiverem livres; o aviso fala só a quantidade, sem nome de jet ski */
    const jn = +p.jetski_qtd === 2 ? "2 jet skis" : "1 jet ski", faixa = `${hh(a0)} às ${hh(a0 + Number(p.jetski_min))} (${jn}${p.jetski_solo ? ", cliente vai pilotar sozinho: conferir a habilitação" : ", com instrutor"})`; /* pilotar sozinho só pagando o valor de sozinho (Rodrigo 2026-12-23) */
    const emb = a?.embarque || p.embarque || "a confirmar", pessoas = String(a?.pessoas || p.pessoas || "-");
    const lancha = (await db.from("lanchas").select("nome").eq("slug", p.lancha).maybeSingle()).data?.nome || p.lancha;
    const ass = [p.lancha, p.data, p.jetski_ini, p.jetski_min, emb].join("|") + (p.jetski_solo ? "|solo" : "") + (+p.jetski_qtd === 2 ? "|2" : ""); /* trocar qual jet ski vai não é mudança para a empresa */
    const info = `${lancha}|${dataBR(p.data)}|${faixa}`;
    const conf = feito.get(`${p.id}|conf`);
    if (!conf) {
      if (await marca(p, "conf", ass, info)) { n++; const r = await zap.enviar(tel, "jet_passeio_confirmado", "pt", [nomeE, lancha, dataBR(p.data), faixa, emb, pessoas]).catch(e => (console.error("wa_jet", e), "erro")); log("conf")(r);
        if (r !== "ok") await desmarca(p, "conf"); } /* não saiu (modelo ainda não aprovado, falha): tenta de novo na próxima rodada */
    } else if (conf.assinatura !== ass) {
      const { data: up } = await db.from("jetski_avisos").update({ assinatura: ass, info, data: p.data, em: new Date().toISOString() }).eq("pedido_id", p.id).eq("tipo", "conf").eq("assinatura", conf.assinatura || "").select("tipo");
      if (up?.length) { n++; const r = await zap.enviar(tel, "jet_passeio_alterado", "pt", [nomeE, lancha, dataBR(p.data), faixa, emb]).catch(e => (console.error("wa_jet", e), "erro")); log("alt")(r);
        if (r !== "ok") await db.from("jetski_avisos").update({ assinatura: conf.assinatura, info: conf.info }).eq("pedido_id", p.id).eq("tipo", "conf").eq("assinatura", ass); }
    }
    if (p.data === amanha && hora >= 18 && hora < 22 && !feito.has(`${p.id}|vespera`) && await marca(p, "vespera", null, info)) {
      n++; const r = await zap.enviar(tel, "jet_passeio_amanha", "pt", [nomeE, lancha, faixa, emb]).catch(e => (console.error("wa_jet", e), "erro")); log("vespera")(r);
      if (r !== "ok") await desmarca(p, "vespera");
    }
  }
  // avisado e não está mais de pé (pedido cancelado ou jet ski tirado): avisa o cancelamento uma vez
  for (const x of ja || []) {
    if (x.tipo !== "conf" || ativos.has(x.pedido_id) || feito.has(`${x.pedido_id}|cancel`)) continue;
    const { data: p } = await db.from("pedidos").select("id, data, status, jetski").eq("id", x.pedido_id).maybeSingle();
    if (p && p.status === "aprovado" && p.jetski) continue; /* ainda de pé (fora da lista por outro motivo) */
    const [lancha, data, faixa] = String(x.info || "").split("|");
    if (await marca({ id: x.pedido_id, data: p?.data || hoje }, "cancel", null, x.info || "")) {
      n++; await zap.enviar(tel, "jet_passeio_cancelado", "pt", [nomeE, lancha || "lancha", data || "", (faixa || "").replace(/ \((.*)\)$/, ", $1")]).then(log("cancel")).catch(e => console.error("wa_jet", e));
    }
  }
  // cliente (Rodrigo 2026-12-23): jet ski adicionado depois e pago, e jet ski trocado pela empresa (quebrou) por um igual ou melhor, sem custo.
  // Só marca depois de enviar (enquanto a Meta não aprova o modelo, tenta de novo na próxima rodada, até o dia do passeio)
  const cliMsg = async (pid: number, modelo: (lg: string, ola: string, lancha: string, p: any) => [string, string[]]) => {
    const { data: p } = await db.from("pedidos").select("id, cliente, lancha, data, horario, bloqueio_id, status, jetski, jetski_ini, jetski_min, jetski_qtd").eq("id", pid).maybeSingle();
    if (!p || p.status !== "aprovado" || !p.jetski || p.data < hoje) return "fora";
    const { data: a } = await db.from("anotacoes").select("cliente, telefone").eq("bloqueio_id", p.bloqueio_id).maybeSingle();
    const cl = p.cliente ? (await db.from("clientes").select("nome, whatsapp").eq("user_id", p.cliente).maybeSingle()).data : null;
    const to = waNum(a?.telefone || cl?.whatsapp); if (!to) return "sem_numero";
    const lg = langCli(p.cliente ? (await db.auth.admin.getUserById(p.cliente)).data?.user?.user_metadata?.lang : null, to);
    const ola = primeiroNome(a?.cliente || cl?.nome) || ({ pt: "tudo bem", en: "there", es: "cliente" } as Record<string, string>)[lg];
    const lancha = (await db.from("lanchas").select("nome").eq("slug", p.lancha).maybeSingle()).data?.nome || p.lancha;
    const [nome, pars] = modelo(lg, ola, lancha, p);
    return await zap.enviar(to, nome, lg, pars).catch(e => (console.error("wa_jet_cli", e), "erro"));
  };
  const faixaCli = (p: any, lg: string) => {
    const [h0, m0] = String(p.jetski_ini).split(":").map(Number), a0 = h0 * 60 + (m0 || 0), b0 = a0 + Number(p.jetski_min || 0);
    const f = (x: number) => lg === "en" ? `${((Math.floor(x / 60) + 11) % 12) + 1}${x % 60 ? ":" + String(x % 60).padStart(2, "0") : ""} ${x < 720 ? "am" : "pm"}` : hh(x);
    return lg === "en" ? `${f(a0)} to ${f(b0)}` : lg === "es" ? `${f(a0)} a ${f(b0)}` : `${f(a0)} às ${f(b0)}`;
  };
  // contatos (Rodrigo 2026-12-25): o cliente recebe o WhatsApp da Búzios Jet Ski e a empresa recebe o do cliente e o do marinheiro,
  // para combinarem em que praia a lancha vai estar. Uma vez cada; só marca depois de enviar (enquanto a Meta não aprova, tenta na próxima rodada).
  const waE = telLeg(String(tel || "")) || String(tel || "");
  for (const p of L) {
    if (!feito.has(`${p.id}|conf`) && !ativos.has(p.id)) continue;
    const info = feito.get(`${p.id}|conf`)?.info || "";
    if (!feito.has(`${p.id}|cli`) && waE) {
      /* Rodrigo 2027-01-01 (caso Felipe, pedido 306): UMA mensagem ao cliente com a confirmação (com instrutor) e o contato da empresa.
         Enquanto a Meta não aprova o modelo junto, usa o antigo só de contato. */
      const junto = await zap.aprovado("jet_confirmado_cliente", "pt_BR").catch(() => false);
      const r = await cliMsg(p.id, (lg, ola, lancha, q) => [junto ? "jet_confirmado_cliente" : "jet_contato_cliente", [ola, lancha, dataBR(q.data), faixaCli(q, lg), waE]]);
      if (r === "ok" || r === "fora" || r === "sem_numero") { if (await marca(p, "cli", null, info)) { feito.set(`${p.id}|cli`, { tipo: "cli" } as any); if (r === "ok") n++; } } else log("cli_contato")(r);
    }
    if (!feito.has(`${p.id}|contatos`)) {
      const { data: a } = await db.from("anotacoes").select("cliente, telefone, marinheiro").eq("bloqueio_id", p.bloqueio_id).maybeSingle();
      const { data: pc } = await db.from("pedidos").select("cliente").eq("id", p.id).maybeSingle();
      const cl = pc?.cliente ? (await db.from("clientes").select("nome, whatsapp").eq("user_id", pc.cliente).maybeSingle()).data : null;
      const cNome = String(a?.cliente || cl?.nome || "").trim() || "-", cTelR = String(a?.telefone || cl?.whatsapp || "").trim();
      const cTel = (telLeg(cTelR) || cTelR) || "-";
      let mx: any = null;
      if (a?.marinheiro) mx = (await db.from("marinheiros").select("nome, telefone").eq("user_id", a.marinheiro).eq("lancha", p.lancha).maybeSingle()).data
        || (await db.from("freelancers").select("nome, telefone").eq("user_id", a.marinheiro).maybeSingle()).data;
      if (!mx) mx = (await db.from("marinheiros").select("nome, telefone").eq("lancha", p.lancha).eq("fixo", true).limit(1).maybeSingle()).data;
      const mar = mx ? [mx.nome, telLeg(String(mx.telefone || "")) || mx.telefone].filter(Boolean).join(" · ") : "a Búzios Lanchas informa no dia";
      const lancha = (await db.from("lanchas").select("nome").eq("slug", p.lancha).maybeSingle()).data?.nome || p.lancha;
      const [h0, m0] = String(p.jetski_ini).split(":").map(Number), a0 = h0 * 60 + (m0 || 0);
      const r = await zap.enviar(tel, "jet_contatos_empresa", "pt", [nomeE, lancha, dataBR(p.data), `${hh(a0)} às ${hh(a0 + Number(p.jetski_min))}${+p.jetski_qtd === 2 ? " (2 jet skis)" : ""}`, cNome, cTel, mar]).catch(e => (console.error("wa_jet", e), "erro"));
      if (r === "ok") { if (await marca(p, "contatos", null, info)) n++; } else log("contatos")(r);
    }
  }
  const { data: xps } = await db.from("jetski_extras").select("id, pedido, avisado").eq("status", "pago").gte("pago_em", new Date(Date.now() - 4 * 864e5).toISOString()).limit(30);
  for (const x of (xps || []).filter((x: any) => !String(x.avisado || "").includes("c"))) {
    /* o cliente já recebeu a mensagem do jet ski com o contato: não manda uma segunda (Rodrigo 2027-01-01, "Pq 2?") */
    const jaCli = feito.has(`${x.pedido}|cli`) || !!(await db.from("jetski_avisos").select("tipo").eq("pedido_id", x.pedido).eq("tipo", "cli").maybeSingle()).data;
    if (jaCli) { await db.from("jetski_extras").update({ avisado: String(x.avisado || "") + "c" }).eq("id", x.id); continue; }
    const r = await cliMsg(x.pedido, (lg, ola, lancha, p) => ["jet_depois_cliente", [ola, lancha, dataBR(p.data), faixaCli(p, lg)]]);
    if (r === "ok" || r === "fora" || r === "sem_numero") { await db.from("jetski_extras").update({ avisado: String(x.avisado || "") + "c" }).eq("id", x.id); if (r === "ok") n++; }
    else log("cli_extra")(r);
  }
  const { data: tcs } = await db.from("jetski_trocas").select("id, pedido, para, superior").is("avisado_em", null).gte("em", new Date(Date.now() - 4 * 864e5).toISOString()).order("id").limit(30);
  const ultima = new Map<number, any>(); for (const t of tcs || []) ultima.set(t.pedido, t); // trocou duas vezes: avisa só a última
  for (const t of tcs || []) {
    if (ultima.get(t.pedido) !== t) { await db.from("jetski_trocas").update({ avisado_em: new Date().toISOString() }).eq("id", t.id); continue; }
    const jm = (await db.from("jetskis").select("nome, modelo").eq("id", t.para).maybeSingle()).data;
    const nomeJ = [jm?.modelo, jm?.nome].filter(Boolean)[0] || "jet ski";
    const r = await cliMsg(t.pedido, (lg, ola, lancha, p) => [t.superior ? "jet_trocado_superior" : "jet_trocado_cliente", [ola, lancha, dataBR(p.data), nomeJ, faixaCli(p, lg)]]);
    if (r === "ok" || r === "fora" || r === "sem_numero") { await db.from("jetski_trocas").update({ avisado_em: new Date().toISOString() }).eq("id", t.id); if (r === "ok") n++; }
    else log("cli_troca")(r);
  }
  return n;
}
// perfil de fotógrafo incompleto (Rodrigo 2026-12-15, caso MIDVERSA): uma mensagem no WhatsApp com o que falta, das 9h às 21h,
// para quem está ativo e ainda escondido do site. Só marca depois de enviar (enquanto a Meta não aprova o modelo, tenta na próxima rodada).
async function fotoPerfil() {
  const zap = criarWa(db);
  await zap.garantir().catch(e => console.error("wa_foto garantir", e)); // cria todos os modelos do fotógrafo na primeira rodada
  const agora = new Date(Date.now() - 3 * 3600 * 1000), hora = agora.getUTCHours();
  if (hora < 9 || hora >= 21) return 0;
  const { data: fs, error } = await db.from("fotografos").select("id, user_id, nome, empresa, foto, diaria, prazo, fotos, videos, whatsapp")
    .eq("ativo", true).eq("oculto", true).is("perfil_aviso_em", null).lt("criado_em", new Date(Date.now() - 3600e3).toISOString()).limit(20);
  if (error) { console.error("foto_perfil", error.message); return 0; }
  let n = 0;
  for (const f of fs || []) {
    const falta: string[] = [];
    if (!f.foto) falta.push("a foto de perfil");
    if (!(+f.diaria > 0)) falta.push("a sua diária");
    if (!f.prazo) falta.push("o prazo de entrega");
    const amostras = (f.fotos || []).length + (f.videos || []).length;
    if (amostras < 2) falta.push(amostras ? "mais 1 exemplo do seu trabalho" : "2 exemplos do seu trabalho");
    if (!(await db.from("asaas_contas").select("wallet_id").eq("user_id", f.user_id).not("wallet_id", "is", null).maybeSingle()).data) falta.push("a conta para receber");
    if (f.empresa && !(await db.from("foto_equipe").select("id").eq("fotografo", f.id).limit(1)).data?.length) falta.push("a sua equipe");
    if (!falta.length) continue;
    const lista = falta.length > 1 ? `${falta.slice(0, -1).join(", ")} e ${falta[falta.length - 1]}` : falta[0];
    const tel = (await db.from("clientes").select("whatsapp").eq("user_id", f.user_id).maybeSingle()).data?.whatsapp || f.whatsapp;
    const nome = f.empresa ? String(f.nome || "").trim() : primeiroNome(f.nome);
    const r = await zap.enviar(tel, "foto_perfil_pendente", "pt", [nome, lista]).catch(e => (console.error("wa_foto perfil", e), "erro"));
    if (r === "ok") { await db.from("fotografos").update({ perfil_aviso_em: new Date().toISOString() }).eq("id", f.id); n++; }
    else console.log("wa_foto perfil", f.id, r);
  }
  return n;
}
// avisos ao marinheiro (Rodrigo 2026-12-01: o fixo da Midas não sabia o horário do passeio; "marinheiros informados mais vezes").
// Quem recebe: quem vai pilotar (anotacoes.marinheiro) e o marinheiro fixo da lancha; fora quem é dono da lancha ou administrador (já têm os avisos deles).
// Passeio com cliente, sem revenda, que não é pré-reserva (valor lançado e sinal zero) e ainda não aconteceu. No app e por e-mail (muitos não ativam o app).
//  - conf: assim que o passeio fica confirmado; se mudar data, horário ou embarque, avisa de novo como "alterado" (tabela mar_avisos, assinatura).
//  - vespera: véspera, das 18h às 22h.  - inicio: ~2 h antes do início (passeio antes das 9h: a partir das 7h).
async function marAvisos() {
  const agora = new Date(Date.now() - 3 * 3600 * 1000), hoje = agora.toISOString().slice(0, 10), hora = agora.getUTCHours() + agora.getUTCMinutes() / 60;
  const amanha = new Date(agora.getTime() + 864e5).toISOString().slice(0, 10), ate = new Date(agora.getTime() + 120 * 864e5).toISOString().slice(0, 10);
  const { data: bs, error } = await db.from("bloqueios").select("id, lancha, data, horario, revenda, anotacoes(cliente, pessoas, embarque, hora_ini, hora_fim, valor, sinal, marinheiro, ajudante_id), realizados(aconteceu)").gte("data", hoje).lte("data", ate);
  if (error) { console.error("mar_avisos", error.message); return 0; }
  const um = (x: any) => Array.isArray(x) ? x[0] : x;
  const vale = (bs || []).filter(b => { const a = um(b.anotacoes);
    if (!a || !String(a.cliente || "").trim() || b.revenda || um(b.realizados)) return false;
    return !(+a.valor > 0 && a.sinal !== null && a.sinal !== "" && +a.sinal === 0); });
  if (!vale.length) return 0;
  const lanchas = [...new Set(vale.map(b => b.lancha))];
  const { data: fx } = await db.from("marinheiros").select("user_id, lancha, nome").in("lancha", lanchas).eq("fixo", true);
  const { data: ds } = await db.from("donos").select("user_id, lancha").in("lancha", lanchas);
  const adms = new Set(((await db.from("admins").select("user_id")).data || []).map(x => x.user_id));
  const ids = vale.map(b => b.id);
  const { data: ja } = await db.from("mar_avisos").select("bloqueio_id, user_id, tipo, assinatura").in("bloqueio_id", ids);
  const feito = new Map((ja || []).map(x => [`${x.bloqueio_id}|${x.user_id}|${x.tipo}`, x.assinatura || ""]));
  const nomesL = new Map<string, string>();
  for (const l of lanchas) nomesL.set(l, (await db.from("lanchas").select("nome").eq("slug", l).maybeSingle()).data?.nome || l);
  const hIni = (b: any, a: any) => a.hora_ini ? (([h, m]) => h + (m || 0) / 60)(String(a.hora_ini).split(":").map(Number)) : INI[b.horario] ?? 99;
  let n = 0;
  const fila = new Map<string, { nome: string; donos: Set<string>; itens: any[] }>();
  for (const b of vale) {
    const a = um(b.anotacoes), donosL = (ds || []).filter(d => d.lancha === b.lancha).map(d => d.user_id);
    const alvo = [...new Set([a.marinheiro, a.ajudante_id, ...(fx || []).filter(m => m.lancha === b.lancha).map(m => m.user_id)].filter(Boolean))]
      .filter(u => !donosL.includes(u) && !adms.has(u));
    if (!alvo.length) continue;
    const ass = [b.data, b.horario, a.hora_ini || "", a.hora_fim || "", a.embarque || ""].join("|");
    const fixoDe = (u: string) => (fx || []).some(m => m.user_id === u && m.lancha === b.lancha);
    for (const u of alvo) {
      const k = (t: string) => `${b.id}|${u}|${t}`;
      const tipos: string[] = [];
      const acordado = hora >= 7 && hora < 23; // confirmado/alterado não acorda ninguém: sai na primeira rodada depois das 7h
      if (acordado && !feito.has(k("conf"))) tipos.push("mar_conf");
      else if (acordado && feito.has(k("conf")) && feito.get(k("conf")) !== ass) tipos.push("mar_alt");
      if (b.data === amanha && hora >= 18 && hora < 22 && !feito.has(k("vespera"))) tipos.push("mar_vespera");
      if (b.data === hoje && hora >= Math.max(hIni(b, a) - 2, 7) && hora < hIni(b, a) && !feito.has(k("inicio"))) tipos.push("mar_inicio");
      if (!tipos.length) continue;
      // grava antes de mandar (a rodada pode se sobrepor): só manda quem conseguiu gravar
      const linhas = tipos.map(t => ({ bloqueio_id: b.id, user_id: u, tipo: t === "mar_alt" ? "conf" : t.slice(4), assinatura: t === "mar_conf" || t === "mar_alt" ? ass : null, em: new Date().toISOString() }));
      const novos = linhas.filter(l => l.tipo !== "conf" || !feito.has(k("conf")));
      const { data: ok } = novos.length ? await db.from("mar_avisos").upsert(novos, { onConflict: "bloqueio_id,user_id,tipo", ignoreDuplicates: true }).select("tipo") : { data: [] };
      const okT = new Set((ok || []).map(x => x.tipo));
      if (tipos.includes("mar_alt")) { const { data: up } = await db.from("mar_avisos").update({ assinatura: ass, em: new Date().toISOString() }).eq("bloqueio_id", b.id).eq("user_id", u).eq("tipo", "conf").eq("assinatura", feito.get(k("conf")) || "").select("tipo"); if (up?.length) okT.add("alt"); }
      const manda = tipos.filter(t => okT.has(t === "mar_alt" ? "alt" : t.slice(4)));
      if (!manda.length) continue;
      const lancha = nomesL.get(b.lancha) || b.lancha;
      const { data: pd } = await db.from("perfis").select("user_id, nome, telefone").in("user_id", donosL.concat(["00000000-0000-0000-0000-000000000000"]));
      const donos = (pd || []).filter(x => x.nome).map(x => x.nome + (x.telefone ? ` · WhatsApp ${x.telefone}` : ""));
      const soAjud = u === a.ajudante_id && u !== a.marinheiro && !fixoDe(u); // ajudante (Rodrigo 2026-12-06): mesmos lembretes, sem cliente nem contato do dono
      const nome = (fx || []).find(m => m.user_id === u)?.nome || (await db.from("freelancers").select("nome").eq("user_id", u).maybeSingle()).data?.nome || (soAjud ? (await db.from("ajudantes").select("nome").eq("user_id", u).eq("lancha", b.lancha).maybeSingle()).data?.nome : "") || "";
      const hor = { pt: horario(b, a, "pt"), en: horario(b, a, "en"), es: horario(b, a, "es") };
      const cliente = !soAjud && (fixoDe(u) || a.marinheiro === u) ? a.cliente || "" : "";
      const f = fila.get(u) || { nome, donos: new Set<string>(), itens: [] as any[] };
      if (!soAjud) donos.forEach(d => f.donos.add(d));
      for (const t of manda) f.itens.push({ t, b, a, lancha, data: b.data, hor, embarque: a.embarque || "", pessoas: a.pessoas ? String(a.pessoas) : "", cliente });
      fila.set(u, f);
    }
  }
  // um aviso por pessoa por rodada: o e-mail sai pelo login do Supabase, que recusa um segundo e-mail ao mesmo endereço em menos de 60 s
  for (const [u, f] of fila) {
    if (f.itens.length === 1) {
      const i = f.itens[0];
      n += await enviar([u], i.t, { id: i.b.id, lancha: i.lancha, data: i.data, hor: i.hor, embarque: i.embarque, pessoas: i.pessoas }, "/login/").catch(e => (console.error("mar push", e), 0));
      await mandarEmail(u, i.t, { b: i.b, a: i.a, lancha: i.lancha, data: dataBR(i.data), embarque: i.embarque, pessoas: i.pessoas, cliente: i.cliente, donos: [...f.donos], nomes: { [u]: f.nome } }).catch(e => console.error("mar email", e));
      continue;
    }
    f.itens.sort((x: any, y: any) => x.data.localeCompare(y.data) || hIni(x.b, x.a) - hIni(y.b, y.a));
    const itens = f.itens.map((i: any) => ({ ...i, dataBR: dataBR(i.data) }));
    // push curto (limite ~4 KB): até 6 passeios e "+N"; id muda a cada rodada para uma lista não apagar a anterior no celular
    const resto = itens.length - 6, curtos = itens.slice(0, 6).concat(resto > 0 ? [{ t: "mais", n: resto }] : []);
    n += await enviar([u], "mar_lista", { id: `lista-${u.slice(0, 8)}-${Date.now().toString(36)}`, itens: curtos, total: itens.length }, "/login/").catch(e => (console.error("mar push", e), 0));
    await mandarEmail(u, "mar_lista", { b: itens[0].b, a: itens[0].a, itens: itens.map((i: any) => ({ ...i, data: i.dataBR })), donos: [...f.donos], nomes: { [u]: f.nome } }).catch(e => console.error("mar email", e));
  }
  return n;
}

// pré-reserva (valor lançado, sinal zero) que passou do prazo sem sinal: apaga, a data volta livre no site e o administrador é avisado (Rodrigo 2026-10-25).
// Prazo contado da criação (Rodrigo 2026-10-30): passeio a 7 dias ou mais 12 h, de 2 a 6 dias 6 h, véspera 2 h, mesmo dia 1 h (igual ao app e ao vencer_pre_pedidos).
// Só passeios de hoje em diante e sem pedido do site ligado (pedido aprovado tem fluxo próprio).
// 2026-11-18: dias contados da criação e, com passeio a 2+ dias, o prazo nunca vence entre 23h e 10h (vai para as 10h; era 9h até 2026-12-10), igual ao _prazo_pre_fim do banco.
// 2+ dias: 3 h desde 29/12/2026 (antes 6 h). Véspera aqui fica em 2 h; a trava a0_pre_prazo_segura do banco segura até o prazo certo (3 h na baixa/média).
const PRAZO6 = Date.parse("2026-12-08T21:00:00Z");
const PRAZO3 = Date.parse("2026-12-29T22:30:00Z"); // 2+ dias = 3 h em qualquer temporada (Rodrigo 2026-12-29), igual ao _prazo_pre_fim
const PRAZO2D = Date.parse("2027-01-01T20:00:00Z"); // depois de amanhã = 2 h (Rodrigo 2027-01-01), igual ao _prazo_pre_fim
const VESP2 = Date.parse("2026-12-26T18:00:00Z"); // véspera 2 h do lançamento (Rodrigo 2026-12-26), igual ao _prazo_pre_fim
const VESP = Date.parse("2026-12-11T00:00:00Z"); // véspera vence no mesmo dia (Rodrigo 2026-12-11) // pré-reservas criadas daqui em diante: 2+ dias = 6 h (Rodrigo 2026-12-08)
const spHora = (ms: number) => new Date(ms - 3 * 3600e3).getUTCHours();
const prazoFim = (criado: string, data: string) => {
  const ini = Date.parse(criado), dl = new Date(ini - 3 * 3600e3).toISOString().slice(0, 10);
  const n = Math.round((Date.parse(data + "T12:00:00Z") - Date.parse(dl + "T12:00:00Z")) / 864e5);
  const novo = ini >= PRAZO6, fim = ini + (n >= 7 && !novo ? 12 : n === 2 && ini >= PRAZO2D ? 2 : n >= 2 ? (ini >= PRAZO3 ? 3 : 6) : n === 1 ? 2 : 1) * 3600e3;
  if (n < 1) return fim;
  // véspera (Rodrigo 2026-12-11, igual ao _prazo_pre_fim): vence sempre no mesmo dia em que foi lançada (até 23h59), com pelo menos 2 h
  // véspera 2 h (Rodrigo 2026-12-26): 2 h do lançamento, nunca antes das 8h; passando das 23h vai para as 8h do dia do passeio
  if (n === 1 && ini >= VESP2) {
    const d0 = Date.parse(dl + "T03:00:00Z"), r = Math.max(ini + 2 * 3600e3, d0 + 8 * 3600e3);
    return r >= d0 + 23 * 3600e3 ? d0 + 32 * 3600e3 : r;
  }
  if (n === 1 && ini >= VESP) {
    const d0 = Date.parse(dl + "T03:00:00Z"), f8 = fim < d0 + 8 * 3600e3 ? d0 + 8 * 3600e3 : fim;
    const r = Math.max(Math.min(f8, d0 + (23 * 60 + 59) * 60e3), ini + 2 * 3600e3);
    // lançada tarde da noite (Rodrigo 2026-12-21, caso Marina/JC Pescador): vencer às 23h ou depois vai para as 8h do dia do passeio
    return r >= d0 + 23 * 3600e3 ? d0 + 32 * 3600e3 : r;
  }
  // 6 h (Rodrigo 2026-12-08, igual ao _prazo_pre_fim): nunca entre 23h e 10h; lançada 17h-19h vence às 22h, depois das 19h às 10h (Rodrigo 2026-12-10)
  const f22 = Date.parse(dl + "T00:00:00Z") + 25 * 3600e3;
  if (n >= 2 && novo && fim >= f22 + 3600e3 && f22 >= ini + 3 * 3600e3) return f22;
  // véspera liberada à noite (pedido 77, 2026-11-19): vai para as 8h do dia do passeio; 2+ dias: 10h (Rodrigo 2026-12-10)
  const ab = n === 1 ? 8 : 10, h = spHora(fim); if (h >= ab && h < 23) return fim;
  // 7+ dias (Rodrigo 2026-12-08, igual ao _prazo_pre_fim): madrugada vira 22h do mesmo dia da pré-reserva, se sobrarem 4 h
  if (n >= 7 && !novo && ini >= Date.parse("2026-12-08T17:00:00Z") && f22 >= ini + 4 * 3600e3) return f22;
  return Date.parse(new Date(fim - 3 * 3600e3).toISOString().slice(0, 10) + "T00:00:00Z") + (ab + 3) * 3600e3 + (h >= 23 ? 864e5 : 0);
};
async function vencerPre() {
  // pedido da pré-reserva (cliente com conta) sem sinal no prazo: o banco cancela, solta a pré-reserva e escreve no chat; aqui o cliente é avisado
  const { data: ps, error: pe } = await db.rpc("vencer_pre_pedidos");
  if (pe) console.error("vencer pedidos", pe.message);
  for (const p of Array.isArray(ps) ? ps : []) { // antes do SQL novo a função devolvia só a contagem
    const lancha = (await db.from("lanchas").select("nome").eq("slug", p.lancha).maybeSingle()).data?.nome || p.lancha;
    await enviar([p.cliente], "venceu_cli", { id: p.id, lancha, data: p.data, horario: p.horario, prz: przDe(p.data) }, "/login/").catch(e => console.error(e));
    await mandarEmail(p.cliente, "venceu_cli", { b: p, a: null, lancha, data: dataBR(p.data), prz: przDe(p.data) }).catch(e => console.error(e));
  }
  const limite = new Date(Date.now() - 1 * 3600 * 1000).toISOString(), hoje = new Date(Date.now() - 3 * 3600 * 1000).toISOString().slice(0, 10);
  const { data: bs, error } = await db.from("bloqueios").select("id, lancha, data, horario, criado_em, anotacoes!inner(cliente, valor, sinal, hora_ini, hora_fim), pedidos(id)")
    .lt("criado_em", limite).gte("data", hoje).gt("anotacoes.valor", 0).eq("anotacoes.sinal", 0);
  if (error) { console.error("vencer", error.message); return 0; }
  const um = (x: any) => Array.isArray(x) ? x[0] : x;
  const vencidas = (bs || []).filter(b => !(b.pedidos || []).length && prazoFim((b as any).criado_em, b.data) <= Date.now());
  if (!vencidas.length) return 0;
  const adms = ((await db.from("admins").select("user_id")).data || []).map(x => x.user_id);
  let n = 0;
  for (const b of vencidas) {
    const { data: a } = await db.from("anotacoes").select("sinal").eq("bloqueio_id", b.id).maybeSingle(); // o sinal pode ter entrado agora
    if (!a || a.sinal === null || +a.sinal !== 0) continue;
    const { data: apagou, error: e } = await db.from("bloqueios").delete().eq("id", b.id).select("id");
    if (e || !apagou?.length) { console.error("vencer apagar", b.id, e?.message); continue; }
    const an = um(b.anotacoes), lancha = (await db.from("lanchas").select("nome").eq("slug", b.lancha).maybeSingle()).data?.nome || b.lancha;
    console.log("pré-reserva vencida", b.id, b.lancha, b.data, b.horario);
    n += await enviar(adms, "venceu", { id: b.id, lancha, data: b.data, horario: b.horario, cliente: an?.cliente || "" }, "/login/");
    for (const ad of adms) await mandarEmail(ad, "venceu", { b, a: an, lancha, data: dataBR(b.data), cliente: an?.cliente || "" }).catch(err => console.error(err));
  }
  return n;
}

// crédito do cliente (Rodrigo 2026-11-02): o sinal virou crédito para usar em até 1 ano na mesma lancha.
// Avisa no chat, no celular e por e-mail: 30 dias antes de vencer e quando vence. Cada aviso uma vez (colunas aviso_vence_em, aviso_venceu_em).
const brlCred = (v: any) => "R$ " + Number(v).toLocaleString("pt-BR", { minimumFractionDigits: Number(v) % 1 ? 2 : 0, maximumFractionDigits: 2 });
async function avisarCredito(c: any, acao: string, chat: boolean) {
  if (!c.cliente) return 0;
  const lancha = (await db.from("lanchas").select("nome").eq("slug", c.lancha).maybeSingle()).data?.nome || c.lancha, valor = brlCred(c.valor);
  if (chat) {
    const tx = acao === "vence" ? `Lembrete: o seu crédito de ${valor} na ${lancha} vence em ${dataBR(c.valido_ate)}. Escolha a nova data e fale com a gente aqui para usar.`
      : `O seu crédito de ${valor} na ${lancha} venceu em ${dataBR(c.valido_ate)}.`;
    let { data: cv } = await db.from("conversas").select("id").eq("tipo", "suporte").eq("cliente", c.cliente).maybeSingle();
    if (!cv && (await db.from("clientes").select("user_id").eq("user_id", c.cliente).maybeSingle()).data)
      cv = (await db.from("conversas").insert({ tipo: "suporte", cliente: c.cliente }).select("id").maybeSingle()).data; // sem chat ainda: cria o de atendimento
    if (cv) {
      await db.from("mensagens").insert({ conversa: cv.id, autor: null, texto: tx, sistema: `credito:${acao}:${c.valor}:${c.lancha}:${c.valido_ate}` });
      await db.from("conversas").update({ ultima_em: new Date().toISOString(), ultima_msg: tx.slice(0, 80), encerrada_em: null }).eq("id", cv.id);
    }
  }
  const n = await enviar([c.cliente], "cred_" + acao, { id: c.id, lancha, valor, ate: c.valido_ate, origem: c.origem_data }, "/login/");
  const { data: cl } = await db.from("clientes").select("nome").eq("user_id", c.cliente).maybeSingle();
  await mandarEmail(c.cliente, ("cred_" + acao) as any, { b: {}, a: null, lancha, valor, ate: c.valido_ate, origem: c.origem_data, nomes: { [c.cliente]: cl?.nome || c.nome || "" } }).catch(e => console.error(e));
  return n;
}
async function creditosAviso() {
  { const h = new Date(Date.now() - 3 * 3600 * 1000).getUTCHours(); if (h < 7 || h >= 23) return 0; } // aviso de crédito não sai de madrugada: o que vence à meia-noite é avisado às 7h (revisão 2026-12-21)
  const hoje = new Date(Date.now() - 3 * 3600 * 1000).toISOString().slice(0, 10), em30 = new Date(Date.now() - 3 * 3600 * 1000 + 30 * 864e5).toISOString().slice(0, 10);
  const semana = new Date(Date.now() - 7 * 864e5).toISOString();
  const { data: cs, error } = await db.from("creditos").select("id, cliente, nome, lancha, valor, valido_ate, criado_em, aviso_vence_em, aviso_venceu_em")
    .is("usado_em", null).is("removido_em", null).not("cliente", "is", null).lte("valido_ate", em30);
  if (error) { if (!/creditos|aviso_/.test(error.message)) console.error("creditos", error.message); return 0; } // sem o SQL ainda: segue sem os avisos
  let n = 0;
  for (const c of cs || []) {
    const acao = c.valido_ate < hoje ? (c.aviso_venceu_em ? null : "venceu") : (c.aviso_vence_em || c.criado_em > semana ? null : "vence");
    if (!acao) continue;
    const col = acao === "venceu" ? "aviso_venceu_em" : "aviso_vence_em";
    const { data: ok } = await db.from("creditos").update({ [col]: new Date().toISOString() }).eq("id", c.id).is(col, null).select("id");
    if (!ok?.length) continue; // outra rodada já avisou
    n += await avisarCredito(c, acao, true).catch(e => (console.error("credito", c.id, e), 0));
  }
  return n;
}

// meia diária condicional resolvida pelo banco (resolver_condicionais, às 20h da véspera): avisa o cliente com conta no celular e por e-mail
// se ficou em 4 horas ou se voltou para a diária (Rodrigo 2026-11-03). Uma vez por passeio (coluna anotacoes.cond_aviso_em).
async function condAviso() {
  const desde = new Date(Date.now() - 2 * 864e5).toISOString();
  const { data: as, error } = await db.from("anotacoes").select("bloqueio_id, cliente, cliente_conta, valor, sinal, hora_ini, hora_fim, cond_resultado, cond_em")
    .in("cond_resultado", ["confirmada", "voltou"]).is("cond_aviso_em", null).gte("cond_em", desde);
  if (error) { if (!/cond_aviso_em/.test(error.message)) console.error("condicional", error.message); return 0; } // sem o SQL ainda: segue sem o aviso
  let n = 0;
  for (const a of as || []) {
    const { data: ok } = await db.from("anotacoes").update({ cond_aviso_em: new Date().toISOString() }).eq("bloqueio_id", a.bloqueio_id).is("cond_aviso_em", null).select("bloqueio_id");
    if (!ok?.length) continue; // outra rodada já avisou
    const { data: b } = await db.from("bloqueios").select("id, lancha, data, horario").eq("id", a.bloqueio_id).maybeSingle();
    if (!b) continue;
    const cli = a.cliente_conta || (await db.from("pedidos").select("cliente").eq("bloqueio_id", b.id).eq("status", "aprovado").limit(1).maybeSingle()).data?.cliente;
    if (!cli) continue; // sem conta: o aviso vai pelo WhatsApp (quadro "WhatsApp pendente")
    const tipo = a.cond_resultado === "voltou" ? "cond_voltou" : "cond_ok";
    const lancha = (await db.from("lanchas").select("nome").eq("slug", b.lancha).maybeSingle()).data?.nome || b.lancha;
    const valor = +a.valor || 0, resto = Math.max(0, valor - (+a.sinal || 0));
    n += await enviar([cli], tipo, { id: b.id, lancha, data: b.data, horario: b.horario, valor }, "/login/").catch(e => (console.error(e), 0));
    const { data: c } = await db.from("clientes").select("nome").eq("user_id", cli).maybeSingle();
    await mandarEmail(cli, tipo as any, { b, a, lancha, data: dataBR(b.data), valor, resto, cartao: await cartaoEmb(b.lancha).catch(() => false), nomes: { [cli]: c?.nome || a.cliente || "" } }).catch(e => console.error(e));
    console.log("condicional avisada", b.id, tipo);
  }
  return n;
}

Deno.serve(async req => {
  if (req.method === "OPTIONS") return new Response(null, { headers: CORS });
  try {
    if (req.method === "GET") return json({ publica: (await chaves()).publica });
    const corpo = await req.clone().json().catch(() => ({}));
    // rodada agendada (pg_cron): só com a chave interna, senão qualquer um com a chave pública disparava a rodada pesada em loop (revisão 22/11)
    if (corpo.tipo === "fim") { const ch = req.headers.get("x-chave") || "";
      const cfg = ch ? (await db.from("resgate_config").select("chave").eq("id", 1).maybeSingle()).data : null;
      if (!(cfg?.chave && ch === cfg.chave)) return json({ erro: "chave" }, 403); }
    if (corpo.tipo === "fim") return json({ enviados: await fins(), inicio: await inicios().catch(e => (console.error("inicio", e), 0)), dono_inicio: await donoInicios().catch(e => (console.error("dono_inicio", e), 0)), marinheiro: await marAvisos().catch(e => (console.error("mar_avisos", e), 0)), fotografo: await fotoAvisos().catch(e => (console.error("foto_avisos", e), 0)), barman: await barAvisos().catch(e => (console.error("bar_avisos", e), 0)), bar_traduz: await barTraduz().catch(e => (console.error("bar_traduz", e), 0)), jetski: await jetAvisos().catch(e => (console.error("jet_avisos", e), 0)), mercado: await mercAvisos().catch(e => (console.error("merc_avisos", e), 0)), foto_perfil: await fotoPerfil().catch(e => (console.error("foto_perfil", e), 0)), vencidas: await vencerPre().catch(e => (console.error("vencer", e), 0)), creditos: await creditosAviso().catch(e => (console.error("creditos", e), 0)), condicionais: await condAviso().catch(e => (console.error("condicional", e), 0)) });
    const token = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
    // o próprio servidor (pagamento automático confirmou a reserva, função asaas/paypal-checkout) entra como administrador
    const srk = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "", sistema = !!srk && token === srk;
    const u = sistema ? null : (await db.auth.getUser(token)).data;
    const uid = sistema ? "00000000-0000-0000-0000-000000000000" : u?.user?.id;
    if (!uid) return json({ erro: "login" }, 401);
    const { tipo, id } = await req.json().catch(() => ({}));
    if (sistema && tipo !== "aprovado" && tipo !== "foto_urgente" && !(tipo === "credito" && ["revenda", "revendida", "revenda_fim"].includes(corpo.acao))) return json({ erro: "tipo" }, 403);
    const admin = sistema || !!(await db.from("admins").select("user_id").eq("user_id", uid).maybeSingle()).data;
    const nomeLancha = async (slug: string) => (await db.from("lanchas").select("nome").eq("slug", slug).maybeSingle()).data?.nome || slug;

    if (tipo === "teste") return json({ enviados: await enviar([uid], "teste", {}, "/login/", typeof corpo.ep === "string" ? corpo.ep : undefined) });

    if (tipo === "credito") {
      if (!admin) return json({ erro: "só o administrador" }, 403);
      const acao = ["removido", "revenda", "revendida", "revenda_fim"].includes(corpo.acao) ? corpo.acao : "novo";
      const { data: c } = await db.from("creditos").select("id, cliente, nome, lancha, valor, valido_ate, origem_data").eq("id", id).maybeSingle();
      if (!c) return json({ erro: "crédito não encontrado" }, 404);
      return json({ enviados: await avisarCredito(c, acao, false) }); // o chat o banco já escreveu (virar_credito / remover_credito)
    }

    if (tipo === "aprovado") {
      if (!admin) return json({ erro: "só o administrador" }, 403);
      const { data: b } = await db.from("bloqueios").select("id, lancha, data, horario").eq("id", id).maybeSingle();
      if (!b) return json({ erro: "passeio não encontrado" }, 404);
      // pré-reserva ainda sem sinal (pedido pendente, sem comprovante): nada de "passeio fechado" para o dono nem
      // "Pagamento do sinal confirmado" no chat do cliente. Tudo sai quando o pagamento entra (asaas/paypal chamam de novo).
      // Caso Clarisse, Midas 28/12 (2026-12-04): lançada pelo painel com sinal vazio, o cliente recebeu confirmação falsa.
      const { data: pp0 } = await db.from("pedidos").select("id, status, comprovante_em").eq("bloqueio_id", b.id).limit(1).maybeSingle();
      if (pp0 && pp0.status === "pendente" && !pp0.comprovante_em) return json({ enviados: 0, pendente: true });
      const { data: ds } = await db.from("donos").select("user_id").eq("lancha", b.lancha);
      const alvo = (ds || []).map(d => d.user_id).filter(x => x !== uid);
      const { data: an } = await db.from("anotacoes").select("marinheiro, cliente, cliente_conta, pessoas, embarque, hora_ini, hora_fim, valor, sinal").eq("bloqueio_id", b.id).maybeSingle();
      const lancha = await nomeLancha(b.lancha);
      // o restante, que o cliente paga ao responsável pela lancha na hora do embarque (Rodrigo, 2026-10-22)
      const restoN = Math.max(0, (+an?.valor || 0) - (+an?.sinal || 0)), resto = restoN ? "R$ " + restoN.toLocaleString("pt-BR") : "";
      // jetski do pedido (revisão 2026-11-15): a equipe da lancha e o dono do jetski ficam sabendo
      const { data: pj } = await db.from("pedidos").select("jetski, jetski_min, jetski_ini").eq("bloqueio_id", b.id).in("status", ["aprovado", "pendente"]).not("jetski", "is", null).limit(1).maybeSingle();
      let jt: any = {};
      if (pj?.jetski && pj.jetski_min && pj.jetski_ini) {
        const [h0, m0] = String(pj.jetski_ini).split(":").map(Number), a0 = h0 * 60 + m0, f0 = a0 + Number(pj.jetski_min);
        const hh = (x: number) => `${Math.floor(x / 60)}h${x % 60 ? String(x % 60).padStart(2, "0") : ""}`;
        jt = { jet: `${hh(a0)} às ${hh(f0)}`, jetEn: `${hh(a0)} to ${hh(f0)}`, jetEs: `${hh(a0)} a ${hh(f0)}` };
        const jd = (await db.from("jetskis").select("dono").eq("id", pj.jetski).maybeSingle()).data?.dono;
        if (jd && jd !== uid) await enviar([jd], "jetski", { ...b, lancha, ...jt }, "/login/").catch(e => console.error("push jetski", e));
      }
      const enviados = await enviar(alvo, "aprovado", { ...b, semMar: !an?.marinheiro, lancha, ...jt }, "/login/");
      const { data: ps } = await db.from("perfis").select("user_id, nome").in("user_id", alvo.length ? alvo : ["00000000-0000-0000-0000-000000000000"]);
      const nomes = Object.fromEntries((ps || []).map(x => [x.user_id, x.nome]));
      const p = { b, a: an, lancha, data: dataBR(b.data), pessoas: an?.pessoas ? String(an.pessoas) : "", embarque: an?.embarque || "", cliente: an?.cliente || "", semMar: !an?.marinheiro, nomes };
      const emails = { donos: 0, cliente: false };
      // dia de navio (Rodrigo 2026-12-24): a venda caiu no Golfinho porque o píer do cadastro tem navio; o dono vê o porquê
      // ("Píer do Golfinho (tem navio no Píer do Centro nesse dia)"). Só na mensagem do dono; o cliente vê só o local.
      const nav = p.embarque ? (await db.rpc("embarque_navio_nota", { p_bloqueio: b.id, p_lang: "pt" }).then(r => r.data, () => null)) : null;
      const pDono = nav ? { ...p, embarque: `${p.embarque} (${nav})` } : p;
      for (const d of alvo) if (await mandarEmail(d, "dono", pDono).catch(e => (console.error(e), false))) emails.donos++;
      if (an?.cliente_conta) {
        const { data: c } = await db.from("clientes").select("nome").eq("user_id", an.cliente_conta).maybeSingle();
        // nome e WhatsApp de todos os donos da lancha, para o cliente combinar o passeio direto com eles
        const { data: pd } = await db.from("perfis").select("nome, telefone").in("user_id", (ds || []).map(d => d.user_id).concat(["00000000-0000-0000-0000-000000000000"]));
        const donos = (pd || []).filter(x => x.nome).map(x => x.nome + (x.telefone ? ` · WhatsApp ${x.telefone}` : ""));
        // sinal pago pela central de pagamento: o recibo está em Meus passeios (Rodrigo 2026-10-29)
        const pid = (await db.from("pedidos").select("id").eq("bloqueio_id", b.id).limit(1).maybeSingle()).data?.id;
        const recibo = !!pid && !!(await db.from("pagamentos_pp").select("pedido").eq("pedido", pid).maybeSingle()).data;
        emails.cliente = await mandarEmail(an.cliente_conta, "cliente", { ...p, donos, resto, recibo, cartao: await cartaoEmb(b.lancha).catch(() => false), nomes: { [an.cliente_conta]: c?.nome || an.cliente || "" } }).catch(e => (console.error(e), false));
      }
      // "Pagamento do sinal confirmado" não vai mais para o chat de atendimento (Rodrigo 2026-12-05): ninguém usa o chat,
      // o aviso só criava notificação à toa. O cliente já recebe a confirmação por e-mail (acima), celular e WhatsApp.
      return json({ enviados, emails });
    }

    if (tipo === "marinheiro") {
      const { data: b } = await db.from("bloqueios").select("id, lancha, data, horario").eq("id", id).maybeSingle();
      if (!b) return json({ erro: "passeio não encontrado" }, 404);
      const dono = !!(await db.from("donos").select("user_id").eq("user_id", uid).eq("lancha", b.lancha).maybeSingle()).data;
      if (!admin && !dono) return json({ erro: "só o administrador ou o dono" }, 403);
      const { data: an } = await db.from("anotacoes").select("marinheiro, cliente, pessoas, embarque, hora_ini, hora_fim").eq("bloqueio_id", b.id).maybeSingle();
      const m = an?.marinheiro;
      if (!m || m === uid) return json({ enviados: 0 });
      const lancha = await nomeLancha(b.lancha);
      const enviados = await enviar([m], "marinheiro", { ...b, lancha }, "/login/");
      const nome = (await db.from("freelancers").select("nome").eq("user_id", m).maybeSingle()).data?.nome
        || (await db.from("marinheiros").select("nome").eq("user_id", m).limit(1).maybeSingle()).data?.nome
        || (await db.from("perfis").select("nome").eq("user_id", m).maybeSingle()).data?.nome || "";
      // contato do dono para o marinheiro; o nome do cliente só vai para o marinheiro fixo da lancha (o freelancer recebe só o passeio)
      const { data: ds } = await db.from("donos").select("user_id").eq("lancha", b.lancha);
      const { data: ps } = await db.from("perfis").select("user_id, nome, telefone").in("user_id", (ds || []).map(d => d.user_id).concat(["00000000-0000-0000-0000-000000000000"]));
      const donos = (ps || []).filter(x => x.user_id !== m && x.nome).map(x => x.nome + (x.telefone ? ` · WhatsApp ${x.telefone}` : ""));
      const fixo = !!(await db.from("marinheiros").select("user_id").eq("user_id", m).eq("lancha", b.lancha).maybeSingle()).data;
      const ehDono = (ds || []).some(d => d.user_id === m); // dono que pilota não tem o botão "Não vou poder ir" (2026-12-07)
      const email = await mandarEmail(m, "mar", { b, a: an, lancha, ehDono, data: dataBR(b.data), pessoas: an?.pessoas ? String(an.pessoas) : "", embarque: an?.embarque || "", cliente: fixo ? an?.cliente || "" : "", donos, nomes: { [m]: nome } }).catch(e => (console.error(e), false));
      return json({ enviados, email });
    }

    // fotógrafo de última hora (Rodrigo 2026-12-09): avisos do pedido urgente. Quem chama só dispara; o que vai e para quem sai da tabela.
    if (tipo === "foto_urgente") {
      const { data: us } = await db.from("foto_urgentes").select("id, pedido, fotografo, status, valor, avisado, responder_ate, pagar_ate").eq("pedido", Number(id)).order("id", { ascending: false }).limit(1);
      const u = us?.[0];
      if (!u) return json({ enviados: 0 });
      const { data: p } = await db.from("pedidos").select("id, cliente, lancha, data, horario, bloqueio_id").eq("id", u.pedido).maybeSingle();
      if (!p || (!admin && p.cliente !== uid && !(await db.from("fotografos").select("id").eq("id", u.fotografo).eq("user_id", uid).maybeSingle()).data)) return json({ erro: "sem acesso" }, 403);
      const { data: f } = await db.from("fotografos").select("user_id, nome").eq("id", u.fotografo).maybeSingle();
      const lancha = await nomeLancha(p.lancha), hh = (t: string) => new Date(new Date(t).getTime() - 3 * 36e5).toISOString().slice(11, 16).replace(":", "h");
      const marca = async (k: string) => { if (String(u.avisado).includes(k)) return false;
        const { data: m } = await db.from("foto_urgentes").update({ avisado: String(u.avisado) + k }).eq("id", u.id).eq("avisado", u.avisado).select("id"); if (m?.length) u.avisado = String(u.avisado) + k; return !!m?.length; };
      let n = 0;
      if (u.status === "pedido" && f && await marca("f"))
        n += await enviar([f.user_id], "foto_urg", { id: `fotourg-${u.id}`, lancha, quando: `${dataBR(p.data)} · ${SLOT.pt[p.horario] || p.horario}`, ate: hh(u.responder_ate) }, "/login/").catch(e => (console.error("foto_urg", e), 0));
      if (u.status === "aceito" && p.cliente && await marca("a")) {
        const tk = (await db.from("pagamentos_pp").select("token").eq("pedido", p.id).maybeSingle()).data?.token;
        n += await enviar([p.cliente], "foto_urg_ok", { id: `fotourg-c-${u.id}`, lancha, foto: f?.nome || "", valor: `R$ ${Number(u.valor).toLocaleString("pt-BR")}`, ate: hh(u.pagar_ate) }, tk ? `/pagar/?p=${p.id}&k=${tk}` : "/login/").catch(e => (console.error("foto_urg_ok", e), 0));
        // WhatsApp com o link do Pix (30 min para pagar: o push sozinho pode passar despercebido)
        if (tk) {
          const an = p.bloqueio_id ? (await db.from("anotacoes").select("cliente, telefone").eq("bloqueio_id", p.bloqueio_id).maybeSingle()).data : null;
          const cl = (await db.from("clientes").select("nome, whatsapp").eq("user_id", p.cliente).maybeSingle()).data;
          const to = waNum(an?.telefone || cl?.whatsapp);
          if (to) {
            const lg = langCli((await db.auth.admin.getUserById(p.cliente)).data?.user?.user_metadata?.lang, to);
            const ola = primeiroNome(an?.cliente || cl?.nome) || ({ pt: "tudo bem", en: "there", es: "cliente" } as Record<string, string>)[lg];
            const r = await criarWa(db).enviar(to, "foto_urgente_aceito", lg, [ola, f?.nome || "", lancha, `R$ ${Number(u.valor).toLocaleString("pt-BR")}`, hh(u.pagar_ate)], `p=${p.id}&k=${tk}`).catch(e => (console.error("wa_foto urg", e), "erro"));
            if (r !== "ok") console.log("wa_foto urg", r);
          }
        }
      }
      if ((u.status === "recusado" || u.status === "expirado") && p.cliente && await marca("r"))
        n += await enviar([p.cliente], "foto_urg_nao", { id: `fotourg-c-${u.id}`, lancha }, "/login/").catch(e => (console.error("foto_urg_nao", e), 0));
      return json({ enviados: n });
    }

    if (tipo === "fotografo_novo") {
      // administrador tornou a pessoa fotógrafo (Usuários): push + e-mail com o que falta no perfil (Rodrigo 2026-12-09)
      if (!admin) return json({ erro: "só o administrador" }, 403);
      const { data: f } = await db.from("fotografos").select("user_id, nome").eq("user_id", String(id || "")).eq("ativo", true).maybeSingle();
      if (!f || f.user_id === uid) return json({ enviados: 0 });
      const enviados = await enviar([f.user_id], "foto_novo", {}, "/login/").catch(e => (console.error("foto_novo push", e), 0));
      const email = await mandarEmail(f.user_id, "foto_novo", { b: { horario: "" }, a: null, nomes: { [f.user_id]: f.nome } }).catch(e => (console.error(e), false));
      return json({ enviados, email });
    }

    if (tipo === "ajudante") {
      // ajudante escalado pelo administrador: só o passeio, nada do cliente (Rodrigo 2026-12-06)
      const { data: b } = await db.from("bloqueios").select("id, lancha, data, horario").eq("id", id).maybeSingle();
      if (!b) return json({ erro: "passeio não encontrado" }, 404);
      // o marinheiro fixo da lancha também troca o ajudante (Rodrigo 2026-12-10)
      const fixoAj = !!(await db.from("marinheiros").select("user_id").eq("user_id", uid).eq("lancha", b.lancha).eq("fixo", true).maybeSingle()).data;
      if (!admin && !fixoAj) return json({ erro: "só o administrador ou o marinheiro fixo" }, 403);
      const { data: an } = await db.from("anotacoes").select("ajudante_id, marinheiro, pessoas, embarque, hora_ini, hora_fim").eq("bloqueio_id", b.id).maybeSingle();
      const aj = an?.ajudante_id;
      if (!aj || aj === uid) return json({ enviados: 0 });
      const lancha = await nomeLancha(b.lancha);
      const enviados = await enviar([aj], "ajudante", { ...b, lancha }, "/login/");
      const nome = (await db.from("ajudantes").select("nome").eq("user_id", aj).eq("lancha", b.lancha).maybeSingle()).data?.nome
        || (await db.from("perfis").select("nome").eq("user_id", aj).maybeSingle()).data?.nome || "";
      const mar = an?.marinheiro ? (await db.from("marinheiros").select("nome").eq("user_id", an.marinheiro).eq("lancha", b.lancha).maybeSingle()).data?.nome
        || (await db.from("freelancers").select("nome").eq("user_id", an.marinheiro).maybeSingle()).data?.nome || "" : "";
      const email = await mandarEmail(aj, "ajud", { b, a: an, lancha, data: dataBR(b.data), pessoas: an?.pessoas ? String(an.pessoas) : "", embarque: an?.embarque || "", marinheiro: mar, nomes: { [aj]: nome } }).catch(e => (console.error(e), false));
      return json({ enviados, email });
    }

    if (tipo === "embarque") {
      // o local de embarque mudou (dono, administrador ou marinheiro fixo): avisa o cliente com conta por e-mail e no celular
      const { data: b } = await db.from("bloqueios").select("id, lancha, data, horario").eq("id", id).maybeSingle();
      if (!b) return json({ erro: "passeio não encontrado" }, 404);
      const dono = !!(await db.from("donos").select("user_id").eq("user_id", uid).eq("lancha", b.lancha).maybeSingle()).data;
      const fixo = !!(await db.from("marinheiros").select("user_id").eq("user_id", uid).eq("lancha", b.lancha).eq("fixo", true).maybeSingle()).data;
      if (!admin && !dono && !fixo) return json({ erro: "sem permissão" }, 403);
      const { data: an } = await db.from("anotacoes").select("cliente, cliente_conta, embarque, hora_ini, hora_fim").eq("bloqueio_id", b.id).maybeSingle();
      if (!an?.embarque) return json({ enviados: 0, email: false });
      const lancha = await nomeLancha(b.lancha);
      // marinheiro fixo mudou: o dono e o administrador ficam sabendo (Rodrigo 2026-10-30), com ou sem conta do cliente
      let equipe = 0;
      if (fixo && !admin && !dono) {
        const nome = (await db.from("marinheiros").select("nome").eq("user_id", uid).eq("lancha", b.lancha).maybeSingle()).data?.nome || "Marinheiro";
        const { data: ds } = await db.from("donos").select("user_id").eq("lancha", b.lancha);
        const { data: ads } = await db.from("admins").select("user_id");
        const alvo = [...new Set([...(ds || []), ...(ads || [])].map(x => x.user_id))].filter(x => x !== uid);
        const antes = String(corpo.antes || "").slice(0, 120);
        equipe = await enviar(alvo, "emb_mar", { ...b, lancha, nome, embarque: an.embarque, cliente: an.cliente || "" }, "/login/");
        const { data: ps } = await db.from("perfis").select("user_id, nome").in("user_id", alvo.length ? alvo : ["00000000-0000-0000-0000-000000000000"]);
        const p = { b, a: an, lancha, nome, data: dataBR(b.data), cliente: an.cliente || "", antes: antes && antes !== an.embarque ? antes : "", embarque: an.embarque, temConta: !!an.cliente_conta, nomes: Object.fromEntries((ps || []).map(x => [x.user_id, x.nome])) };
        for (const d of alvo) await mandarEmail(d, "emb_mar", p).catch(e => console.error(e));
      }
      if (!an.cliente_conta) return json({ enviados: 0, email: false, equipe });
      const enviados = await enviar([an.cliente_conta], "embarque", { ...b, lancha, embarque: an.embarque }, "/login/");
      const { data: c } = await db.from("clientes").select("nome").eq("user_id", an.cliente_conta).maybeSingle();
      const email = await mandarEmail(an.cliente_conta, "embarque", { b, a: an, lancha, data: dataBR(b.data), embarque: an.embarque, nomes: { [an.cliente_conta]: c?.nome || an.cliente || "" } }).catch(e => (console.error(e), false));
      return json({ enviados, email, equipe });
    }

    if (tipo === "alterado") {
      // reserva alterada (aprovada pelo administrador ou mudada por ele no formulário): avisa o cliente com conta, com o antes e o depois
      if (!admin) return json({ erro: "só o administrador" }, 403);
      const { data: r } = await db.from("alteracoes_pedidas").select("id, bloqueio_id, status, antes, condicional").eq("id", id).maybeSingle();
      if (!r || r.status !== "aprovada" || !r.antes) return json({ erro: "alteração não encontrada" }, 404);
      const { data: b } = await db.from("bloqueios").select("id, lancha, data, horario").eq("id", r.bloqueio_id).maybeSingle();
      if (!b) return json({ erro: "passeio não encontrado" }, 404);
      const { data: an } = await db.from("anotacoes").select("cliente, cliente_conta, pessoas, valor, sinal, hora_ini, hora_fim, cond_ate, cond_valor").eq("bloqueio_id", b.id).maybeSingle();
      const cli = an?.cliente_conta || (await db.from("pedidos").select("cliente").eq("bloqueio_id", b.id).eq("status", "aprovado").limit(1).maybeSingle()).data?.cliente;
      if (!cli) return json({ enviados: 0, email: false });
      const lancha = await nomeLancha(b.lancha), x = r.antes as any;
      const mostraValor = +x.valor > 0 && +an?.valor > 0 && +x.valor !== +an?.valor;
      const antes = { ...x, nome: x.lancha === b.lancha ? lancha : await nomeLancha(x.lancha), mostraValor };
      const depois = { nome: lancha, data: b.data, horario: b.horario, pessoas: an?.pessoas, valor: an?.valor, hora_ini: an?.hora_ini, hora_fim: an?.hora_fim, mostraValor };
      const ate = an?.cond_ate ? new Date(new Date(an.cond_ate).getTime() - 3 * 3600 * 1000).toISOString().slice(0, 10) : null;
      const cond = r.condicional && ate && an?.cond_valor ? { ate: dataBR(ate), valor: an.cond_valor } : null;
      const enviados = await enviar([cli], "alterado", { ...b, lancha }, "/login/");
      const { data: c } = await db.from("clientes").select("nome").eq("user_id", cli).maybeSingle();
      const email = await mandarEmail(cli, "alterado", { b, a: an, lancha, data: dataBR(b.data), antes, depois, cond, nomes: { [cli]: c?.nome || an?.cliente || "" } }).catch(e => (console.error(e), false));
      return json({ enviados, email });
    }

    if (tipo === "avaliar") {
      // o administrador confirmou que o passeio aconteceu: pede a avaliação ao cliente com conta (celular e e-mail)
      const { data: b } = await db.from("bloqueios").select("id, lancha, data, horario").eq("id", id).maybeSingle();
      if (!b) return json({ erro: "passeio não encontrado" }, 404);
      const { data: og } = await db.from("anotacoes").select("origem").eq("bloqueio_id", b.id).maybeSingle();
      const dono = !!(await db.from("donos").select("user_id").eq("user_id", uid).eq("lancha", b.lancha).maybeSingle()).data;
      if (!admin && !(dono && og?.origem !== "buzios")) return json({ erro: "só o administrador ou o dono (passeio de fora)" }, 403);
      const { data: r } = await db.from("realizados").select("aconteceu").eq("bloqueio_id", b.id).maybeSingle();
      if (!r?.aconteceu) return json({ enviados: 0, email: false });
      const { data: an } = await db.from("anotacoes").select("cliente, cliente_conta, hora_ini, hora_fim").eq("bloqueio_id", b.id).maybeSingle();
      const cli = an?.cliente_conta || (await db.from("pedidos").select("cliente").eq("bloqueio_id", b.id).eq("status", "aprovado").limit(1).maybeSingle()).data?.cliente;
      if (!cli) return json({ enviados: 0, email: false });
      if (await avaliacaoPausada(b.id)) return json({ enviados: 0, email: false, pausada: true }); // cliente reclamou (Rodrigo 2026-11-20)
      const lancha = await nomeLancha(b.lancha);
      const cup = await cupomDo(b.id, cli).catch(e => (console.error(e), null));
      const enviados = await enviar([cli], "avaliar", { ...b, lancha, cup }, "/login/?avaliar=1");
      const { data: c } = await db.from("clientes").select("nome").eq("user_id", cli).maybeSingle();
      // o administrador confirma pelo app, que já manda o e-mail da avaliação pela função "avaliacao" (link que entra logado): aqui só o dono manda e-mail, para o cliente não receber dois
      const email = admin ? false : await mandarEmail(cli, "avaliar", { b, a: an, lancha, cup, data: dataBR(b.data), nomes: { [cli]: c?.nome || an?.cliente || "" } }).catch(e => (console.error(e), false));
      return json({ enviados, email });
    }

    if (tipo === "recusou") {
      const { data: b } = await db.from("bloqueios").select("id, lancha, data, horario").eq("id", id).maybeSingle();
      if (!b) return json({ erro: "passeio não encontrado" }, 404);
      const { data: an } = await db.from("anotacoes").select("marinheiro, marinheiro_recusou, pessoas, embarque, hora_ini, hora_fim").eq("bloqueio_id", b.id).maybeSingle();
      // só quem acabou de sair (o nome gravado por recusar_passeio é o dele) dispara o aviso
      const meu = (await db.from("marinheiros").select("nome").eq("user_id", uid).eq("lancha", b.lancha).maybeSingle()).data?.nome
        || (await db.from("freelancers").select("nome").eq("user_id", uid).maybeSingle()).data?.nome || "Marinheiro";
      if (an?.marinheiro || an?.marinheiro_recusou !== meu) return json({ enviados: 0 });
      const { data: ds } = await db.from("donos").select("user_id").eq("lancha", b.lancha);
      const { data: ads } = await db.from("admins").select("user_id");
      const alvo = [...new Set([...(ds || []), ...(ads || [])].map(x => x.user_id))].filter(x => x !== uid);
      const lancha = await nomeLancha(b.lancha);
      const enviados = await enviar(alvo, "recusou", { ...b, lancha, nome: meu }, "/login/");
      const { data: ps } = await db.from("perfis").select("user_id, nome").in("user_id", alvo.length ? alvo : ["00000000-0000-0000-0000-000000000000"]);
      const p = { b, a: an, lancha, nome: meu, data: dataBR(b.data), pessoas: an?.pessoas ? String(an.pessoas) : "", embarque: an?.embarque || "", nomes: Object.fromEntries((ps || []).map(x => [x.user_id, x.nome])) };
      let emails = 0;
      for (const d of alvo) if (await mandarEmail(d, "saiu", p).catch(e => (console.error(e), false))) emails++;
      return json({ enviados, emails });
    }

    if (tipo === "fotos") { // o dono enviou fotos da lancha: avisa o administrador para aprovar
      const l = String(corpo.lancha || "");
      const desde = new Date(Date.now() - 10 * 60 * 1000).toISOString();
      const { data: ps } = await db.from("fotos_pendentes").select("id").eq("lancha", l).eq("enviado_por", uid).gte("criado_em", desde);
      if (!ps?.length) return json({ enviados: 0 });
      const { data: ads } = await db.from("admins").select("user_id");
      const alvo = (ads || []).map(a => a.user_id).filter(x => x !== uid);
      return json({ enviados: await enviar(alvo, "fotos", { lancha: await nomeLancha(l), n: ps.length }, "/login/?fotos=1") });
    }

    // o operador (Lucas) lançou um pedido ou pediu uma alteração: avisa o administrador para aprovar (Rodrigo 2026-10-30)
    if (tipo === "op_pedido" || tipo === "op_pre" || tipo === "op_alteracao" || tipo === "op_comprovante") {
      const op = (await db.from("papeis_painel").select("papel").eq("user_id", uid).maybeSingle()).data?.papel === "operador";
      /* o vendedor também lança pedido para o Rodrigo aprovar: aqui só o pedido dele mesmo (Rodrigo 2026-10-31) */
      const vend = !op && !admin && tipo === "op_pedido";
      if (!op && !admin && !vend) return json({ erro: "sem acesso" }, 403);
      const dez = Date.now() - 10 * 60 * 1000, brl = (v: any) => +v > 0 ? `R$ ${Number(v).toLocaleString("pt-BR")}` : "";
      let p: any, b: any, a: any;
      if (tipo === "op_pedido") {
        const { data: c } = await db.from("consultas").select("id, lancha, data, horario, pessoas, nome, valor, sinal, hora_ini, hora_fim, criado_por, criado_em, vendedor, comissao_vend").eq("id", id).maybeSingle();
        if (!c || c.criado_por !== uid || (vend && c.vendedor !== uid)) return json({ erro: "pedido não encontrado" }, 404);
        if (Date.parse(c.criado_em) < dez) return json({ enviados: 0 });
        const quem = c.vendedor ? ((await db.from("perfis").select("nome").eq("user_id", c.vendedor).maybeSingle()).data?.nome
          || (await db.from("clientes").select("nome").eq("user_id", c.vendedor).maybeSingle()).data?.nome || "vendedor").split(" ")[0] : "";
        b = c; a = c; p = { id: c.id, lancha: await nomeLancha(c.lancha), data: c.data, horario: c.horario, pessoas: String(c.pessoas || ""), cliente: c.nome || "", valor: brl(c.valor), sinal: brl(c.sinal), quem, com: c.vendedor ? brl(c.comissao_vend) : "", o: await origem({ p_consulta: c.id }) };
      } else if (tipo === "op_pre") {
        b = (await db.from("bloqueios").select("id, lancha, data, horario, criado_por, criado_em").eq("id", id).maybeSingle()).data;
        if (!b || b.criado_por !== uid) return json({ erro: "pré-reserva não encontrada" }, 404);
        if (Date.parse(b.criado_em) < dez) return json({ enviados: 0 });
        a = (await db.from("anotacoes").select("cliente, pessoas, valor, sinal_combinado, hora_ini, hora_fim").eq("bloqueio_id", id).maybeSingle()).data || {};
        p = { id: b.id, lancha: await nomeLancha(b.lancha), data: b.data, horario: b.horario, pessoas: String(a.pessoas || ""), cliente: a.cliente || "", valor: brl(a.valor), sinal: brl(a.sinal_combinado), o: await origem({ p_bloqueio: b.id }) };
      } else if (tipo === "op_comprovante") {
        a = (await db.from("anotacoes").select("cliente, comprovante_por, comprovante_em").eq("bloqueio_id", id).maybeSingle()).data;
        if (!a || a.comprovante_por !== uid || !a.comprovante_em) return json({ erro: "comprovante não encontrado" }, 404);
        if (Date.parse(a.comprovante_em) < dez) return json({ enviados: 0 });
        b = (await db.from("bloqueios").select("id, lancha, data, horario").eq("id", id).maybeSingle()).data;
        if (!b) return json({ erro: "passeio não encontrado" }, 404);
        p = { id: b.id, lancha: await nomeLancha(b.lancha), data: b.data, horario: b.horario, cliente: a.cliente || "", o: await origem({ p_bloqueio: b.id }) };
      } else {
        const { data: r } = await db.from("alteracoes_pedidas").select("id, bloqueio_id, motivo, status, criado_por, criado_em").eq("id", id).maybeSingle();
        if (!r || r.criado_por !== uid) return json({ erro: "alteração não encontrada" }, 404);
        if (r.status !== "pendente" || Date.parse(r.criado_em) < dez) return json({ enviados: 0 });
        b = (await db.from("bloqueios").select("id, lancha, data, horario").eq("id", r.bloqueio_id).maybeSingle()).data;
        a = (await db.from("anotacoes").select("cliente, hora_ini, hora_fim").eq("bloqueio_id", r.bloqueio_id).maybeSingle()).data;
        if (!b) return json({ erro: "passeio não encontrado" }, 404);
        p = { id: r.id, lancha: await nomeLancha(b.lancha), data: b.data, horario: b.horario, cliente: a?.cliente || "", motivo: r.motivo || "", o: await origem({ p_bloqueio: b.id }) };
      }
      const { data: ads } = await db.from("admins").select("user_id");
      const alvo = (ads || []).map(x => x.user_id).filter(x => x !== uid);
      const enviados = await enviar(alvo, tipo, p, tipo === "op_comprovante" ? "/login/" : "/login/?pedidos=1");
      let emails = 0;
      for (const x of alvo) if (await mandarEmail(x, tipo, { ...p, b, a, data: dataBR(p.data) }).catch(e => (console.error(e), false))) emails++;
      return json({ enviados, emails });
    }

    if (tipo === "pedido") {
      const { data: p } = await db.from("pedidos").select("id, cliente, lancha, data, horario, pessoas, embarque, criado_em, avisado_em, bloqueio_id").eq("id", id).maybeSingle();
      if (!p || p.cliente !== uid) return json({ erro: "pedido não encontrado" }, 404);
      if (p.avisado_em || Date.now() - Date.parse(p.criado_em) > 10 * 60 * 1000) return json({ enviados: 0 });
      const { data: marcado } = await db.from("pedidos").update({ avisado_em: new Date().toISOString() }).eq("id", p.id).is("avisado_em", null).select("id");
      if (!marcado?.length) return json({ enviados: 0 });
      // Pedido com bloqueio_id nasceu de uma pré-reserva já lançada pela equipe/Lucas (o cliente só abriu o link ?c=, às vezes horas
      // depois): a equipe já sabe dela e o pagamento já está liberado. "Nova reserva pelo site" aqui confundia (Rodrigo 01/12, JC Pescador).
      if (p.bloqueio_id != null) return json({ enviados: 0, motivo: "pre_reserva_da_equipe" });
      const { data: ads } = await db.from("admins").select("user_id");
      const alvo = (ads || []).map(a => a.user_id), lancha = await nomeLancha(p.lancha), o = await origem({ p_pedido: p.id });
      const enviados = await enviar(alvo, "pedido", { ...p, lancha, o }, "/login/");
      const { data: c } = await db.from("clientes").select("nome, whatsapp").eq("user_id", uid).maybeSingle();
      // Nome da reserva (o que o cliente deu no WhatsApp) vence o nome da conta.
      const nomeReserva = p.bloqueio_id ? (await db.from("anotacoes").select("cliente").eq("bloqueio_id", p.bloqueio_id).maybeSingle()).data?.cliente : null;
      const dados = { b: p, a: null, lancha, data: dataBR(p.data), pessoas: String(p.pessoas || ""), embarque: p.embarque || "", cliente: (nomeReserva || "").trim() || c?.nome || "", whats: c?.whatsapp || "", o };
      let emails = 0;
      for (const a of alvo) if (await mandarEmail(a, "pedido", dados).catch(e => (console.error(e), false))) emails++;
      return json({ enviados, emails });
    }
    return json({ erro: "tipo" }, 400);
  } catch (e) {
    console.error(e);
    return json({ erro: "falhou" }, 500);
  }
});
