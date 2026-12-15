// Revisão semanal de peso do site e do painel (Rodrigo 15/12/2026: "testar as páginas do site, o painel,
// tudo, pelo menos uma vez por semana, para ver se está pesado e se dá para deixar mais leve").
//
// Abre cada página como um celular comum em 4G (rede e processador mais lentos, igual ao teste do Google)
// e mede: quanto baixa, quantos arquivos, quando a página aparece (LCP), quanto o processador fica travado
// (TBT), e a segunda visita (com cache). Aponta o que dá para aliviar: imagem grande demais para o lugar,
// imagem que não é webp/avif, arquivo de texto sem compressão, arquivo sem cache, script pesado.
// Compara com a semana anterior (peso-anterior.json, se existir) e marca o que piorou.
//
// Uso: node scripts/peso-semanal.mjs [base-buzios] [base-bordazul]
// Saída: peso-site.json e peso-site.md na pasta atual. Só lê páginas públicas; não faz login nem grava nada.

import fs from "node:fs";
import { chromium } from "playwright";

const BASE = (process.argv[2] || process.env.PESO_BASE || "https://lanchaembuzios.com.br").replace(/\/$/, "");
const BASE_BZ = (process.argv[3] || process.env.PESO_BASE_BZ || "https://bordazul.com.br").replace(/\/$/, "");

const PAGINAS = [
  ["Home Búzios (PT)", BASE + "/"],
  ["Home Búzios (EN)", BASE + "/en/"],
  ["Lancha Miss Bardot", BASE + "/lancha/miss-bardot/"],
  ["Painel / app (login)", BASE + "/login/"],
  ["Pagamento (/pagar)", BASE + "/pagar/"],
  ["Área do dono (/dono)", BASE + "/dono/"],
  ["Aprovar (dono)", BASE + "/aprovar/"],
  ["Búzios dicas", BASE + "/buziosdicas/"],
  ["Bordazul home", BASE_BZ + "/"],
];

// Limites de referência (Google, celular). Acima disso a página é marcada como pesada.
const LIM = { lcp: 2500, tbt: 300, kb: 1600, req: 80 };
const PIOROU = 0.15; // 15% mais pesada que a semana anterior

const kb = (b) => Math.round(b / 1024);
const ms = (x) => (x == null ? "-" : `${(x / 1000).toFixed(1)} s`);
const tipoDe = (mime, url) => {
  mime = (mime || "").toLowerCase();
  if (mime.includes("javascript") || /\.m?js(\?|$)/.test(url)) return "js";
  if (mime.includes("css")) return "css";
  if (mime.includes("html")) return "html";
  if (mime.startsWith("image/")) return "img";
  if (mime.includes("font") || /\.woff2?(\?|$)/.test(url)) return "fonte";
  if (mime.startsWith("video/") || mime.startsWith("audio/")) return "video";
  if (mime.includes("json")) return "dados";
  return "outro";
};
const curto = (u) => {
  try { const x = new URL(u); return (x.host === new URL(BASE).host ? "" : x.host) + x.pathname.replace(/^(.{70}).+$/, "$1…"); }
  catch { return u.slice(0, 80); }
};

// Coleta LCP, tarefas longas (TBT) e o tamanho real x exibido das imagens, dentro da página.
const COLETOR = () => {
  window.__peso = { lcp: 0, tbt: 0, longas: 0 };
  try {
    new PerformanceObserver((l) => { for (const e of l.getEntries()) window.__peso.lcp = e.startTime; })
      .observe({ type: "largest-contentful-paint", buffered: true });
    new PerformanceObserver((l) => { for (const e of l.getEntries()) { window.__peso.longas++; window.__peso.tbt += Math.max(0, e.duration - 50); } })
      .observe({ type: "longtask", buffered: true });
  } catch {}
};

async function medir(browser, nome, url) {
  // Celular médio em 4G, mesmos números do teste de celular do Google (Lighthouse).
  const ctx = await browser.newContext({
    viewport: { width: 412, height: 823 }, deviceScaleFactor: 1.75, isMobile: true, hasTouch: true,
    userAgent: "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Mobile Safari/537.36 BuziosPesoSemanal",
    locale: "pt-BR",
  });
  await ctx.addInitScript(COLETOR);
  const page = await ctx.newPage();
  const cdp = await ctx.newCDPSession(page);
  await cdp.send("Network.enable");
  await cdp.send("Network.emulateNetworkConditions", { offline: false, latency: 150, downloadThroughput: (1.6 * 1024 * 1024) / 8, uploadThroughput: (750 * 1024) / 8 });
  await cdp.send("Emulation.setCPUThrottlingRate", { rate: 4 });

  const reqs = new Map();
  cdp.on("Network.responseReceived", (e) => {
    const h = Object.fromEntries(Object.entries(e.response.headers || {}).map(([k, v]) => [k.toLowerCase(), String(v)]));
    reqs.set(e.requestId, { url: e.response.url, mime: e.response.mimeType, status: e.response.status, h, bytes: 0, cache: e.response.fromDiskCache || e.response.fromServiceWorker });
  });
  cdp.on("Network.loadingFinished", (e) => { const r = reqs.get(e.requestId); if (r) r.bytes = e.encodedDataLength; });

  const r = { nome, url, ok: false };
  const t0 = Date.now();
  try {
    const resp = await page.goto(url, { waitUntil: "load", timeout: 90000 });
    r.status = resp ? resp.status() : 0;
    r.load = Date.now() - t0;
    await page.waitForLoadState("networkidle", { timeout: 20000 }).catch(() => {});
    await page.evaluate(() => window.scrollTo(0, document.body.scrollHeight)).catch(() => {});
    await page.waitForTimeout(2500);
    await page.evaluate(() => window.scrollTo(0, 0)).catch(() => {});
    await page.waitForTimeout(500);
    const v = await page.evaluate(() => {
      const nav = performance.getEntriesByType("navigation")[0] || {};
      const imgs = [...document.images].filter((i) => i.complete && i.naturalWidth && i.getBoundingClientRect().width > 0)
        .map((i) => ({ src: i.currentSrc || i.src, nat: i.naturalWidth, mostra: Math.round(i.getBoundingClientRect().width), lazy: i.loading === "lazy",
          acima: i.getBoundingClientRect().top < innerHeight }));
      return { ...window.__peso, dcl: nav.domContentLoadedEventEnd || 0, html: document.documentElement.outerHTML.length,
        scriptInline: [...document.scripts].filter((s) => !s.src).reduce((a, s) => a + s.text.length, 0), imgs,
        heap: performance.memory ? performance.memory.usedJSHeapSize : 0 };
    });
    Object.assign(r, v);
    r.ok = r.status > 0 && r.status < 400;

    // Segunda visita (cliente que volta): o que ainda baixa de novo.
    let segunda = 0;
    for (const x of reqs.values()) x.primeira = true;
    const antes = new Set(reqs.keys());
    const t1 = Date.now();
    await page.reload({ waitUntil: "load", timeout: 90000 }).catch(() => {});
    r.load2 = Date.now() - t1;
    await page.waitForTimeout(1500);
    for (const [id, x] of reqs) if (!antes.has(id)) segunda += x.bytes || 0;
    r.kb2 = kb(segunda);
  } catch (e) {
    r.erro = String(e.message || e).split("\n")[0];
  }

  const primeira = [...reqs.values()].filter((x) => x.primeira);
  r.req = primeira.length;
  r.bytes = primeira.reduce((a, x) => a + (x.bytes || 0), 0);
  r.porTipo = {};
  for (const x of primeira) { const t = tipoDe(x.mime, x.url); r.porTipo[t] = (r.porTipo[t] || 0) + (x.bytes || 0); }
  r.maiores = primeira.slice().sort((a, b) => b.bytes - a.bytes).slice(0, 8).map((x) => ({ url: x.url, kb: kb(x.bytes), tipo: tipoDe(x.mime, x.url) }));

  // O que dá para aliviar nesta página.
  const dicas = [];
  for (const x of primeira) {
    const t = tipoDe(x.mime, x.url);
    if (["js", "css", "html", "dados"].includes(t) && x.bytes > 20 * 1024 && !x.h["content-encoding"])
      dicas.push(`Sem compressão (gzip/br): ${curto(x.url)} (${kb(x.bytes)} KB)`);
    const cc = x.h["cache-control"] || "";
    const idade = +(cc.match(/max-age=(\d+)/) || [0, 0])[1];
    if (["img", "fonte", "video"].includes(t) && x.status === 200 && x.bytes > 10 * 1024 && idade < 86400 && !/immutable/.test(cc))
      dicas.push(`Sem cache longo (${cc || "nenhum"}): ${curto(x.url)} (${kb(x.bytes)} KB)`);
    if (t === "img" && x.bytes > 60 * 1024 && !/webp|avif|svg/.test(x.mime || ""))
      dicas.push(`Imagem ${(x.mime || "").replace("image/", "")} pesada, dá para virar webp: ${curto(x.url)} (${kb(x.bytes)} KB)`);
    if (t === "js" && x.bytes > 150 * 1024) dicas.push(`Script grande: ${curto(x.url)} (${kb(x.bytes)} KB)`);
  }
  for (const i of r.imgs || []) {
    if (i.nat > i.mostra * 2.5 && i.nat > 600) dicas.push(`Imagem ${i.nat}px mostrada em ${i.mostra}px (dá para baixar uma menor): ${curto(i.src)}`);
    if (!i.acima && !i.lazy && !/^data:/.test(i.src)) dicas.push(`Imagem fora da tela sem loading="lazy": ${curto(i.src)}`);
  }
  if ((r.scriptInline || 0) > 300 * 1024) dicas.push(`JavaScript dentro do HTML: ${kb(r.scriptInline)} KB (não fica em cache separado; baixa de novo toda vez que o HTML muda)`);
  r.dicas = [...new Set(dicas)].slice(0, 15);
  delete r.imgs;
  await ctx.close();
  return r;
}

// Mais 2 páginas de lancha tiradas do sitemap (as lanchas mudam; a Miss Bardot sempre entra).
try {
  const sm = await (await fetch(BASE + "/sitemap.xml")).text();
  const outras = [...new Set([...sm.matchAll(/<loc>([^<]+\/lancha\/([^<\/]+)\/)<\/loc>/g)]
    .filter((m) => !/\/(en|es)\//.test(m[1]) && m[2] !== "miss-bardot").map((m) => m[1]))].slice(0, 2);
  PAGINAS.splice(3, 0, ...outras.map((u) => ["Lancha " + u.split("/lancha/")[1].replace(/\/$/, ""), u]));
} catch {}

const browser = await chromium.launch(process.env.PW_CHROMIUM ? { executablePath: process.env.PW_CHROMIUM } : {});
const res = [];
for (const [nome, url] of PAGINAS) {
  const r = await medir(browser, nome, url);
  res.push(r);
  console.log(`${r.ok ? "ok " : "ERR"} ${nome}: ${kb(r.bytes)} KB, ${r.req} arquivos, LCP ${ms(r.lcp)}, TBT ${Math.round(r.tbt || 0)} ms ${r.erro || ""}`);
}
await browser.close();

let ant = null;
try { ant = JSON.parse(fs.readFileSync("peso-anterior.json", "utf8")); } catch {}
const antDe = (u) => ant?.paginas?.find((p) => p.url === u);

const linhas = [];
const alertas = [];
for (const r of res) {
  const a = antDe(r.url);
  const pesada = [];
  if (!r.ok) pesada.push(`não abriu (${r.erro || r.status})`);
  if (r.lcp > LIM.lcp) pesada.push(`aparece em ${ms(r.lcp)}`);
  if (r.tbt > LIM.tbt) pesada.push(`trava ${Math.round(r.tbt)} ms`);
  if (kb(r.bytes) > LIM.kb) pesada.push(`baixa ${kb(r.bytes)} KB`);
  if (r.req > LIM.req) pesada.push(`${r.req} arquivos`);
  if (a && a.bytes && r.bytes > a.bytes * (1 + PIOROU)) pesada.push(`ficou ${Math.round((r.bytes / a.bytes - 1) * 100)}% mais pesada que na semana passada`);
  if (a && a.lcp && r.lcp > a.lcp * (1 + PIOROU) && r.lcp - a.lcp > 300) pesada.push(`ficou ${ms(r.lcp - a.lcp)} mais lenta que na semana passada`);
  r.alertas = pesada;
  if (pesada.length) alertas.push(`- **${r.nome}**: ${pesada.join("; ")}`);
  const dif = a && a.bytes ? ` (${r.bytes >= a.bytes ? "+" : ""}${kb(r.bytes - a.bytes)})` : "";
  linhas.push(`| ${pesada.length ? "⚠️" : "✅"} ${r.nome} | ${kb(r.bytes)}${dif} | ${r.req} | ${ms(r.lcp)} | ${Math.round(r.tbt || 0)} ms | ${r.kb2 ?? "-"} KB |`);
}

const md = [
  `# Peso do site e do painel - ${new Date().toISOString().slice(0, 10)}`,
  "",
  "Celular médio em 4G (mesmo teste de celular do Google). Referência: aparecer em até 2,5 s, travar até 300 ms, baixar até 1,6 MB.",
  "",
  alertas.length ? "## Precisa de atenção\n\n" + alertas.join("\n") : "## Tudo dentro do limite",
  "",
  "| Página | KB baixados (dif. semana) | Arquivos | Aparece (LCP) | Travado (TBT) | 2ª visita |",
  "|---|---|---|---|---|---|",
  ...linhas,
  "",
  "## Onde dá para aliviar",
  "",
  ...res.flatMap((r) => (r.dicas.length ? [`### ${r.nome}`, ...r.dicas.map((d) => `- ${d}`), "", "Maiores arquivos: " + r.maiores.map((m) => `${curto(m.url)} ${m.kb} KB`).join(" · "), ""] : [])),
].join("\n");

fs.writeFileSync("peso-site.json", JSON.stringify({ data: new Date().toISOString(), base: BASE, paginas: res }, null, 1));
fs.writeFileSync("peso-site.md", md + "\n");
console.log("\n" + md);
