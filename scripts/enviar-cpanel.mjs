// Envio do site pela API do cPanel (HostGator), quando o FTP falha (Rodrigo 2026-12-20: o FTP da HostGator respondeu
// "552 Disk full" o dia todo com a conta usando 245 MB de 150 GB; já tinha acontecido em 01/12).
// Usa o mesmo arquivo de controle do FTP-Deploy-Action (.ftp-deploy-sync-state.json, hash sha256 de cada arquivo):
// manda só o que mudou, apaga o que saiu do site e grava o controle de novo, para o próximo envio por FTP continuar de onde parou.
// Segredos: CPANEL_TOKEN (chave da API do cPanel); CPANEL_USER, CPANEL_HOST e CPANEL_DIR têm padrão da conta atual.
// Teste sem mexer no servidor: SIMULAR=1 (só lista o que faria).
import { createHash } from "node:crypto";
import { readdirSync, readFileSync, statSync } from "node:fs";
import { join, posix } from "node:path";

const HOST = process.env.CPANEL_HOST || "sh-pro00164.hostgator.com.br";
const USER = process.env.CPANEL_USER || "rodr3094";
const DIR = (process.env.CPANEL_DIR || "/home1/rodr3094/missbardot.com.br").replace(/\/+$/, "");
const TOKEN = process.env.CPANEL_TOKEN || "";
const SIMULAR = process.env.SIMULAR === "1";
const BASE = process.env.CPANEL_BASE || `https://${HOST}:2083`; // CPANEL_BASE só para teste local
const ESTADO = ".ftp-deploy-sync-state.json";
const MAX_APAGAR = 60; // mais que isso de uma vez é estranho (lista local errada?): não apaga nada e avisa
const LOTE_ARQ = 8, LOTE_BYTES = 24 * 1024 * 1024;

// mesmos "exclude" do passo do FTP em .github/workflows/deploy.yml
const EXCLUI = [
  (p) => p.split("/").some((s) => s.startsWith(".git")), // **/.git* e **/.git*/**
  (p) => p.startsWith(".github/"),
  (p) => p === "README.md" || p === "CLAUDE.md" || p === "SEGURANCA.md",
  (p) => p.startsWith("scripts/") || p.startsWith("supabase/") || p.startsWith(".claude/") || p.startsWith("graphify-out/"),
  (p) => p.startsWith("node_modules/") || p.split("/").includes("node_modules"),
  (p) => /^package[^/]*\.json$/.test(p),
];
export const excluido = (p) => EXCLUI.some((f) => f(p));

export function listarLocal(raiz) {
  const arqs = new Map(), pastas = new Set();
  const anda = (rel) => {
    for (const e of readdirSync(join(raiz, rel), { withFileTypes: true })) {
      const p = rel ? `${rel}/${e.name}` : e.name;
      if (e.isDirectory()) {
        if (excluido(p + "/x")) continue;
        pastas.add(p); anda(p);
      } else if (e.isFile()) {
        if (excluido(p)) continue;
        const buf = readFileSync(join(raiz, p));
        arqs.set(p, { size: buf.length, hash: createHash("sha256").update(buf).digest("hex") });
      }
    }
  };
  anda("");
  // pasta que ficou vazia depois das exclusões não vai (o FTP-Deploy-Action também não cria)
  for (const d of [...pastas]) if (![...arqs.keys()].some((f) => f.startsWith(d + "/"))) pastas.delete(d);
  return { arqs, pastas };
}

export function planejar(local, remoto) {
  const rArq = new Map(), rPas = new Set();
  for (const x of remoto?.data || []) x.type === "folder" ? rPas.add(x.name) : rArq.set(x.name, x.hash);
  const enviar = [...local.arqs].filter(([n, v]) => rArq.get(n) !== v.hash).map(([n]) => n).sort();
  const criar = [...local.pastas].filter((d) => !rPas.has(d)).sort((a, b) => a.split("/").length - b.split("/").length || a.localeCompare(b));
  const apagar = [...rArq.keys()].filter((n) => !local.arqs.has(n) && !excluido(n)).sort();
  return { enviar, criar, apagar };
}

export function estadoNovo(local) {
  const data = [
    ...[...local.pastas].map((name) => ({ name, type: "folder" })),
    ...[...local.arqs].map(([name, v]) => ({ hash: v.hash, name, size: v.size, type: "file" })),
  ].sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));
  return {
    description: "DO NOT DELETE THIS FILE. This file is used to keep track of which files have been synced in the most recent deployment. If you delete this file a resync will need to be done (which can take a while) - read more: https://github.com/SamKirkland/FTP-Deploy-Action",
    version: "1.0.0", generatedTime: Date.now(), data,
  };
}

const H = () => ({ authorization: `cpanel ${USER}:${TOKEN}` });
async function uapi(mod, fn, params = {}, body) {
  const q = new URLSearchParams(params).toString();
  const r = await fetch(`${BASE}/execute/${mod}/${fn}${q && !body ? "?" + q : ""}`, { method: body ? "POST" : "GET", headers: H(), body });
  const t = await r.text();
  let j; try { j = JSON.parse(t); } catch { throw new Error(`${mod}/${fn}: HTTP ${r.status} resposta não é JSON`); }
  if (!r.ok || j.status !== 1) throw new Error(`${mod}/${fn}: HTTP ${r.status} ${JSON.stringify(j.errors || "").slice(0, 300)}`);
  return j.data;
}
async function api2(mod, fn, params) {
  const q = new URLSearchParams({ cpanel_jsonapi_apiversion: "2", cpanel_jsonapi_module: mod, cpanel_jsonapi_func: fn, ...params });
  const r = await fetch(`${BASE}/json-api/cpanel?${q}`, { headers: H() });
  const j = await r.json().catch(() => null);
  const res = j?.cpanelresult;
  if (!r.ok || !res || res.error || (res.event && res.event.result !== 1)) throw new Error(`${mod}/${fn}: HTTP ${r.status} ${String(res?.error || "").slice(0, 300)}`);
  return res.data;
}

async function principal() {
  const raiz = process.cwd();
  if (!TOKEN && !SIMULAR) { console.error("sem CPANEL_TOKEN: não dá para enviar pelo cPanel"); process.exit(1); }
  const local = listarLocal(raiz);
  let remoto = null;
  try { remoto = JSON.parse((await uapi("Fileman", "get_file_content", { dir: DIR, file: ESTADO })).content); }
  catch (e) { if (!SIMULAR) throw new Error("não consegui ler o controle do servidor (" + e.message + "): paro para não reenviar o site inteiro às cegas"); }
  const { enviar, criar, apagar } = planejar(local, remoto);
  const bytes = enviar.reduce((s, n) => s + local.arqs.get(n).size, 0);
  console.log(`cPanel: ${local.arqs.size} arquivos no site; enviar ${enviar.length} (${(bytes / 1048576).toFixed(1)} MB), criar ${criar.length} pastas, apagar ${apagar.length}`);
  if (SIMULAR) { console.log({ enviar: enviar.slice(0, 40), criar, apagar }); return; }

  for (const d of criar) {
    const pai = posix.dirname(d), nome = posix.basename(d);
    try { await api2("Fileman", "mkdir", { path: pai === "." ? DIR : `${DIR}/${pai}`, name: nome }); }
    catch (e) { if (!/exist/i.test(e.message)) throw e; }
  }
  // envia por pasta, em lotes
  const porPasta = new Map();
  for (const n of enviar) { const d = posix.dirname(n); (porPasta.get(d) || porPasta.set(d, []).get(d)).push(n); }
  let feitos = 0;
  for (const [d, ns] of porPasta) {
    for (let i = 0; i < ns.length;) {
      const fd = new FormData(); fd.append("dir", d === "." ? DIR : `${DIR}/${d}`); fd.append("overwrite", "1");
      let k = 0, tam = 0;
      while (i < ns.length && k < LOTE_ARQ && (k === 0 || tam + local.arqs.get(ns[i]).size <= LOTE_BYTES)) {
        const n = ns[i++]; tam += local.arqs.get(n).size; k++;
        fd.append(`file-${k}`, new Blob([readFileSync(join(raiz, n))]), posix.basename(n));
      }
      const r = await uapi("Fileman", "upload_files", {}, fd);
      if (r?.failed) throw new Error(`upload_files em ${d}: ${r.failed} falharam ${JSON.stringify(r.uploads || []).slice(0, 300)}`);
      feitos += k;
    }
  }
  console.log(`cPanel: ${feitos} arquivos enviados`);
  if (apagar.length > MAX_APAGAR) console.log(`cPanel: ${apagar.length} arquivos para apagar é muito de uma vez; não apaguei nenhum (confira a lista)`);
  else for (const n of apagar) {
    try { await api2("Fileman", "fileop", { op: "unlink", sourcefiles: `${DIR}/${n}` }); console.log("apagado", n); }
    catch (e) { console.log("não apaguei", n, e.message); }
  }
  // controle novo: arquivos que não apaguei continuam nele, para tentar de novo no próximo envio
  const est = estadoNovo(local);
  if (apagar.length > MAX_APAGAR) for (const x of remoto?.data || []) if (x.type === "file" && apagar.includes(x.name)) est.data.push(x);
  await uapi("Fileman", "save_file_content", {}, new URLSearchParams({ dir: DIR, file: ESTADO, content: JSON.stringify(est, null, 4) }));
  console.log("cPanel: envio terminado e controle gravado");
}

if (import.meta.url === `file://${process.argv[1]}`) principal().catch((e) => { console.error("cPanel: falhou:", e.message); process.exit(1); });
