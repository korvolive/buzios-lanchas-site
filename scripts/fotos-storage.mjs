// Envia para o Storage do Supabase as fotos guardadas em supabase/storage/<bucket>/<pasta>/<arquivo>.
// Uso: node scripts/fotos-storage.mjs <arquivo> [<arquivo> ...]
// Só aceita o bucket "lanchas", pastas jetski-<uuid>, lancha-..., e imagens jpg/png/webp.
import { readFile } from "node:fs/promises";

const TOKEN = process.env.SUPABASE_ACCESS_TOKEN;
const REF = process.env.PROJECT_REF || "sqoperylsqcbcjpcrlnp";
if (!TOKEN) { console.log("Sem SUPABASE_ACCESS_TOKEN: nada enviado."); process.exit(0); }

const OK = /^supabase\/storage\/(lanchas)\/(jetski-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\/([A-Za-z0-9._-]+\.(jpe?g|png|webp))$/;
const TIPO = { jpg: "image/jpeg", jpeg: "image/jpeg", png: "image/png", webp: "image/webp" };

const r = await fetch(`https://api.supabase.com/v1/projects/${REF}/api-keys?reveal=true`, { headers: { Authorization: `Bearer ${TOKEN}` } });
if (!r.ok) throw new Error(`api-keys HTTP ${r.status}`);
const ks = await r.json();
const k = ks.find((x) => x.name === "service_role" && x.api_key) || ks.find((x) => x.type === "secret" && x.api_key);
if (!k) throw new Error("não achei chave de servidor");
console.log(`::add-mask::${k.api_key}`);
const chave = k.api_key;

let falhou = 0;
for (const arq of process.argv.slice(2)) {
  const m = arq.match(OK);
  if (!m) { console.log(`ignorado (fora do padrão): ${arq}`); continue; }
  const [, bucket, pasta, nome, ext] = m;
  const h = { apikey: chave, "Content-Type": TIPO[ext], "x-upsert": "true", "Cache-Control": "max-age=31536000" };
  if (!chave.startsWith("sb_")) h.Authorization = `Bearer ${chave}`;
  const u = await fetch(`https://${REF}.supabase.co/storage/v1/object/${bucket}/${pasta}/${nome}`, { method: "POST", headers: h, body: await readFile(arq) });
  if (u.ok) console.log(`enviado: ${bucket}/${pasta}/${nome}`);
  else { falhou++; console.log(`FALHOU ${u.status}: ${bucket}/${pasta}/${nome} ${(await u.text()).slice(0, 200)}`); }
}
if (falhou) process.exit(1);
