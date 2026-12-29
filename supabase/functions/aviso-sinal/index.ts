// Búzios Lanchas: aviso de sinal pago ao administrador (Rodrigo 2026-11-13: WhatsApp e e-mail).
// POST { id: <pedido>, email?: false }  com a sessão do operador (a VPS) ou do administrador.
// Manda o e-mail aos administradores (só se o pagamento tiver menos de 6 horas e uma vez só por pedido)
// e devolve { emails, info } com forma, valor e quem trouxe, que a VPS usa no aviso do WhatsApp
// (o operador não lê pagamentos_asaas nem a rpc origem_reserva).
// E-mail pelo mesmo caminho do notificar: modelo "Magic Link" do Supabase com user_metadata.msg/assunto.
import { createClient } from "npm:@supabase/supabase-js@2.45.4";

const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
const CORS = { "access-control-allow-origin": "*", "access-control-allow-headers": "authorization, apikey, content-type, x-client-info", "access-control-allow-methods": "POST, OPTIONS" };
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...CORS, "content-type": "application/json" } });
const dataBR = (d: string) => d.split("-").reverse().join("/");
const brl = (v: any) => `R$ ${Number(v).toLocaleString("pt-BR", { minimumFractionDigits: Number(v) % 1 ? 2 : 0, maximumFractionDigits: 2 })}`;
const HOR: Record<string, string> = { manha: "10h às 14h", tarde: "14h às 18h", dia: "10h às 17h", noite: "noite" };
const hm = (x: string) => { const [h, m] = x.split(":").map(Number); return h + "h" + (m ? String(m).padStart(2, "0") : ""); };
const QUEM: Record<string, (n: string) => string> = { vendedor: n => n ? `vendedor ${n}` : "vendedor", parceiro: n => n ? `parceiro ${n}` : "parceiro", lucas: () => "Lucas, pelo WhatsApp", dono: n => n ? `dono da lancha ${n}` : "dono da lancha", painel: () => "painel da Búzios Lanchas", site: () => "site, cliente direto" };

Deno.serve(async req => {
  if (req.method === "OPTIONS") return new Response(null, { headers: CORS });
  if (req.method !== "POST") return json({ erro: "método" }, 405);
  try {
    const token = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
    const uid = (await db.auth.getUser(token)).data?.user?.id;
    if (!uid) return json({ erro: "sem sessão" }, 401);
    const admin = !!(await db.from("admins").select("user_id").eq("user_id", uid).maybeSingle()).data;
    const op = (await db.from("papeis_painel").select("papel").eq("user_id", uid).maybeSingle()).data?.papel === "operador";
    if (!admin && !op) return json({ erro: "sem acesso" }, 403);

    const corpo = await req.json().catch(() => ({}));
    const id = Number(corpo.id);
    if (!(id > 0)) return json({ erro: "id" }, 400);
    const { data: pd } = await db.from("pedidos").select("id, cliente, lancha, data, horario, pessoas, bloqueio_id, repasse_dono, hora_ini, hora_fim, preco_cliente, sinal_valor").eq("id", id).maybeSingle();
    if (!pd) return json({ erro: "pedido não encontrado" }, 404);
    const pa = (await db.from("pagamentos_asaas").select("metodo, valor, pago_em, wallet_id, parcelas").eq("pedido", id).not("pago_em", "is", null).order("pago_em", { ascending: false }).limit(1).maybeSingle()).data;
    const pp = pa ? null : (await db.from("pagamentos_pp").select("pago_em, pago_valor").eq("pedido", id).not("pago_em", "is", null).maybeSingle()).data;
    const pagoEm = pa?.pago_em || pp?.pago_em;
    if (!pagoEm) return json({ erro: "sem pagamento" }, 404);

    const an = pd.bloqueio_id ? (await db.from("anotacoes").select("cliente, pessoas, hora_ini, hora_fim, valor, sinal").eq("bloqueio_id", pd.bloqueio_id).maybeSingle()).data : null;
    const cli = String((await db.from("clientes").select("nome").eq("user_id", pd.cliente).maybeSingle()).data?.nome || an?.cliente || "").trim();
    const lancha = (await db.from("lanchas").select("nome").eq("slug", pd.lancha).maybeSingle()).data?.nome || pd.lancha;
    const hi = an?.hora_ini || pd.hora_ini, hf = an?.hora_fim || pd.hora_fim;
    const horario = hi && hf ? `${hm(String(hi))} às ${hm(String(hf))}` : HOR[pd.horario] || pd.horario;
    let o: any = null;
    try { const r = await db.rpc("origem_reserva", { p_pedido: pd.id, ...(pd.bloqueio_id ? { p_bloqueio: pd.bloqueio_id } : {}) }); o = r.data; } catch (_) { o = null; }
    const quem = o?.tipo && QUEM[o.tipo] ? QUEM[o.tipo](String(o.nome || "").trim()) : "";
    // forma de pagamento com parcelas e se foi sinal ou valor total (Rodrigo 2026-12-06); a VPS mostra info.forma no WhatsApp
    const np = pa && Array.isArray(pa.parcelas) && pa.parcelas.length > 1 ? pa.parcelas.length : 1;
    const formaBase = pa ? (pa.metodo === "cartao" ? (np > 1 ? `cartão em ${np}x` : "cartão") : "Pix") : "PayPal";
    const aV = +(an?.valor || 0), aS = +(an?.sinal || 0);
    const total = aV > 0 ? aV : +pd.preco_cliente || 0, sinalV = aS > 0 ? aS : +pd.sinal_valor || 0;
    const resto = total > 0 && sinalV > 0 ? Math.max(0, Math.round((total - sinalV) * 100) / 100) : null;
    const tipo = resto == null ? "" : resto > 0.005 ? "sinal" : "valor total";
    const tipoTxt = resto == null ? "" : resto > 0.005 ? `sinal; faltam ${brl(resto)} no embarque` : "valor total";
    const info = {
      pedido: pd.id, cliente: cli, lancha, data: pd.data, horario, pessoas: an?.pessoas || pd.pessoas || null,
      valor: pa ? brl(pa.valor) : String(pp?.pago_valor || ""), forma: formaBase + (tipoTxt ? ` (${tipoTxt})` : ""), forma_base: formaBase, tipo, resto: resto != null && resto > 0.005 ? brl(resto) : "",
      repasse: +pd.repasse_dono > 0 ? brl(pd.repasse_dono) : "", sem_conta_dono: !!pa && !pa.wallet_id && +pd.repasse_dono > 0, quem, pago_em: pagoEm,
    };
    // vendedor fica sabendo que a venda dele foi confirmada (Rodrigo 2026-12-29); uma vez por pedido (guarda no aviso-vendedor), só pagamento recente
    if (Date.now() - Date.parse(pagoEm) <= 6 * 3600 * 1000) {
      // devolve à VPS o WhatsApp para o vendedor (info.vendedor_wa: tel, lang, texto, vars); só vem na primeira chamada do pedido
      const av = await fetch(Deno.env.get("SUPABASE_URL") + "/functions/v1/aviso-vendedor", { method: "POST", headers: { authorization: "Bearer " + token, apikey: Deno.env.get("SUPABASE_ANON_KEY") || "", "content-type": "application/json" }, body: JSON.stringify({ tipo: "sinal", id: pd.id }) }).then(r => r.json()).catch(e => (console.error("aviso-vendedor", e), null));
      if (av?.whatsapp) (info as any).vendedor_wa = av.whatsapp;
    }
    if (corpo.email === false || Date.now() - Date.parse(pagoEm) > 6 * 3600 * 1000) return json({ emails: 0, info });

    const linhas = [`Cliente: ${cli}`, `Data: ${dataBR(pd.data)}`, `Horário: ${horario}`, ...(info.pessoas ? [`Pessoas: ${info.pessoas}`] : []),
      `Valor pago: ${info.valor}`, `Forma de pagamento: ${formaBase}`, ...(tipo ? [`Pago: ${tipo === "sinal" ? `sinal (faltam ${info.resto} no embarque)` : "valor total"}`] : []), ...(info.repasse ? [`Parte do dono: ${info.repasse}${info.sem_conta_dono ? " (fica no saldo dele até a conta no Asaas ser aprovada)" : ""}`] : []),
      ...(quem ? [`Quem trouxe: ${quem}`] : [])];
    // Rodrigo 2026-12-05: venda de parceiro/vendedor aparece já no assunto (lancha, data e quem vendeu), para ver se estão rendendo.
    const venda = o?.tipo === "vendedor" || o?.tipo === "parceiro";
    const rot = tipo === "valor total" ? "Pagamento total" : "Sinal pago";
    const assunto = `${rot} (${formaBase}): ${lancha} · ${dataBR(pd.data)}${cli ? " · " + cli : ""}${venda && quem ? " · " + quem : ""}`;
    // 2026-11-14 (revisão de segurança, OK do Rodrigo): o e-mail sai uma vez só por pedido; repetir a chamada só devolve as informações.
    const ja = (await db.from("auditoria").select("id").eq("tabela", "pedidos").eq("operacao", "AVISO_SINAL_EMAIL").eq("registro", String(pd.id)).limit(1)).data;
    if (ja?.length) return json({ emails: 0, info, repetido: true });
    await db.from("auditoria").insert({ tabela: "pedidos", operacao: "AVISO_SINAL_EMAIL", registro: String(pd.id), quem: uid, depois: { pedido: pd.id } });
    const { data: ads } = await db.from("admins").select("user_id");
    let emails = 0;
    for (const a of ads || []) {
      const u = (await db.auth.admin.getUserById(a.user_id)).data?.user;
      if (!u?.email || !u.email_confirmed_at || /@sem-email\.lanchaembuzios\.com\.br$/.test(u.email)) continue;
      const meta = { ...(u.user_metadata || {}) };
      const primeiro = String(meta.nome || meta.full_name || "").trim().split(" ")[0];
      const msg = { lang: "pt", oi: primeiro ? `Olá, ${primeiro}!` : "Olá!", texto: `${rot} por ${formaBase}: ${lancha}.${venda && quem ? ` Venda: ${quem}.` : ""}`, linhas, nota: "A reserva já está confirmada e o cliente recebeu o recibo.", botao: "Abrir as reservas" };
      await db.auth.admin.updateUserById(u.id, { user_metadata: { ...meta, msg, assunto } });
      const { error } = await db.auth.signInWithOtp({ email: u.email, options: { shouldCreateUser: false, emailRedirectTo: "https://www.lanchaembuzios.com.br/login/" } });
      await db.auth.admin.updateUserById(u.id, { user_metadata: { ...meta, msg: null, assunto: null } });
      if (error) console.error("email", error.message); else emails++;
    }
    return json({ emails, info });
  } catch (e) {
    console.error(e);
    return json({ erro: "falhou" }, 500);
  }
});
