/* Marca Bordazul (2026-11-16): o mesmo site de Búzios (vitrine, conta e pagamento) aberto por bordazul.com.br/buzios
   aparece com o nome, as cores e a fonte do Bordazul, para o cliente não sentir que saiu do Bordazul.
   Fora do bordazul.com.br este arquivo não faz nada. Carregado cedo, no <head>, por index.html, login/ e pagar/. */
(function(){
  var h = location.hostname;
  var d = document, de = d.documentElement;
  var BZ = /(^|\.)bordazul\.com\.br$/.test(h) || /^bordazul\.(test|localhost)$/.test(h);
  var LOGO = '<svg class="bz-logo" width="34" height="34" viewBox="0 0 32 32" aria-hidden="true"><circle cx="16" cy="16" r="16" fill="#0a63e8"/><path d="M5 18c2.2 0 2.2-2 4.4-2s2.2 2 4.4 2 2.2-2 4.4-2 2.2 2 4.4 2 2.2-2 4.4-2" fill="none" stroke="#fff" stroke-width="2.4" stroke-linecap="round"/><path d="M8 23c2 0 2-1.6 4-1.6s2 1.6 4 1.6 2-1.6 4-1.6 2 1.6 4 1.6" fill="none" stroke="#f5b82e" stroke-width="2.4" stroke-linecap="round"/></svg>';

  /* cores e fonte do Bordazul por cima das variáveis do site de Búzios.
     Desde 2026-12-19 (Etapa 1 da troca de marca, pedido do Rodrigo) valem também no lanchaembuzios.com.br:
     lá o nome continua Búzios Lanchas, com o símbolo das ondas e "por Bordazul" no logo. */
  de.setAttribute("data-cores", "bordazul");
  var f = d.createElement("link"); f.rel = "stylesheet";
  f.href = "https://fonts.googleapis.com/css2?family=Urbanist:wght@400;500;600;700;800&display=swap"; f.id = "marca-fonte";
  if(!d.getElementById("marca-fonte")) d.head.appendChild(f);
  var C = ':root[data-cores="bordazul"]', SEC = 'html[data-cores="bordazul"]:not([data-cid])';
  var velho = d.getElementById("marca-css"); if(velho) velho.remove(); /* páginas geradas antes de 2026-12-19 podem trazer uma cópia antiga */
  var st = d.createElement("style"); st.id = "marca-css";
  st.textContent =
    C + '{--sea:#0a63e8;--sea-deep:#071c35;--brass:#f5b82e;--brass-ink:#2a1d00;--chip:#e6effd;--bg:#f4f7fb;--line:#dbe4f0;--ink:#0d1b2e;--muted:#56657a;--full:#071c35;' +
      '--display:"Urbanist",ui-sans-serif,system-ui,sans-serif;--body:"Urbanist",ui-sans-serif,system-ui,sans-serif}' +
    /* no escuro o texto também clareia (22/12: o recibo do /pagar ficava com texto escuro em fundo escuro) */
    '@media (prefers-color-scheme:dark){' + C + ':not([data-theme="light"]){--sea:#6fa8ff;--sea-deep:#06142a;--brass:#ffc94d;--chip:#14284a;--bg:#071223;--line:#1b2c47;--ink:#e8eef7;--muted:#9fb0c7;--full:#6fa8ff}}' +
    C + '[data-theme="dark"]{--sea:#6fa8ff;--sea-deep:#06142a;--brass:#ffc94d;--chip:#14284a;--bg:#071223;--line:#1b2c47;--ink:#e8eef7;--muted:#9fb0c7;--full:#6fa8ff}' +
    /* seções escuras e botões que tinham o azul-petróleo da Búzios Lanchas escrito direto (cidades com cor própria, como Angra, ficam como estão) */
    SEC + ' #roteiro{background:#071c35;--ink:#eef3fa;--muted:#b3c3da;--surface:#0d2a4d;--line:#23406a;--sea:#8fb8ff;--sea-deep:#06142a;--chip:#12305a}' +
    SEC + ' #duvidas{background:#0b3f91;--ink:#eef3fa;--muted:#c9d7ee;--surface:#114aa3;--line:#3a67b3;--sea:#cfe0ff;--sea-deep:#071c35;--chip:#1553b3}' +
    SEC + ' .car-track i,' + SEC + ' .car-btn{background:#071c35}' +
    SEC + ' .hero.hero-foto,' + SEC + ' .card.feat{background:#071c35;border-color:#071c35}' + SEC + ' .hero-ph{background:#0b2a4f}' +
    SEC + ' .hero-foto .trust{background:rgba(7,28,53,.5)}' + SEC + ' .hero-text .guar{background:rgba(7,28,53,.66)}' +
    '@media (max-width:760px){' + SEC + ' .hero-ph::after{background:linear-gradient(180deg,rgba(7,28,53,0),#071c35)}}' +
    '[data-cores="bordazul"] .logo .bz-logo{flex:none}' +
    /* "por Bordazul" debaixo do nome (só no lanchaembuzios; no bordazul.com.br o nome já é Bordazul) */
    '[data-marca="bordazul"] .bz-por{display:none!important}.logo .bz-por{display:block;font:700 11px/1 var(--display);letter-spacing:.01em;color:var(--muted);margin-top:4px;text-transform:none}' +
    '.logo .bz-por b{color:#0a63e8;font-weight:800}' +
    'html.on-boat header.top .logo .bz-por{color:rgba(255,255,255,.72)}html.on-boat header.top .logo .bz-por b{color:#8fb8ff}' +
    '.logo .bz-por::before{content:"por "}html[lang^="en"] .logo .bz-por::before{content:"by "}' +
    '[data-endosso="bordazul"] .logo small{display:none!important}' +
    /* o app da Búzios Lanchas não é oferecido no Bordazul */
    '[data-marca="bordazul"] #gapill,[data-marca="bordazul"] #gamodal,[data-marca="bordazul"] .get-app,[data-marca="bordazul"] footer div:has(> h3[data-t="footApp"]){display:none!important}';
  d.head.appendChild(st);
  var mt0 = d.querySelector('meta[name="theme-color"]'); if(mt0) mt0.setAttribute("content", "#071c35");

  if(!BZ){
    /* lanchaembuzios.com.br: troca só o símbolo do logo e põe "por Bordazul"; textos, endereços e SEO ficam da Búzios Lanchas */
    de.setAttribute("data-endosso", "bordazul");
    var poe = function(){
      var a = d.querySelectorAll("a.logo");
      for(var i = 0; i < a.length; i++){
        var lg = a[i], sv = lg.querySelector("svg:not(.bz-logo)");
        if(sv){ sv.insertAdjacentHTML("afterend", LOGO); sv.remove(); }
        var nm = lg.querySelector(":scope > span");
        if(nm && !nm.querySelector(".bz-por")) nm.insertAdjacentHTML("beforeend", '<span class="bz-por"><b>Bordazul</b></span>');
      }
    };
    if(d.readyState === "loading") d.addEventListener("DOMContentLoaded", poe); else poe();
    return;
  }
  window.MARCA = "bordazul";
  window.MARCA_BASE = "/buzios";
  de.setAttribute("data-marca", "bordazul");
  /* no bordazul.com.br o nome já é Bordazul: nada de "por Bordazul" (2026-12-19: páginas geradas traziam a linha do lanchaembuzios) */
  de.removeAttribute("data-endosso");
  var tiraPor = function(){ var q = d.querySelectorAll(".bz-por"); for(var i = 0; i < q.length; i++) q[i].remove(); };
  if(d.readyState === "loading") d.addEventListener("DOMContentLoaded", tiraPor); else tiraPor();

  /* nome: "a Búzios Lanchas" vira "o Bordazul" (Bordazul é masculino) */
  var R = [
    [/\bda Búzios Lanchas/g, "do Bordazul"], [/\bDa Búzios Lanchas/g, "Do Bordazul"],
    [/\bna Búzios Lanchas/g, "no Bordazul"], [/\bNa Búzios Lanchas/g, "No Bordazul"],
    [/\bpela Búzios Lanchas/g, "pelo Bordazul"], [/\bPela Búzios Lanchas/g, "Pelo Bordazul"],
    [/à Búzios Lanchas/g, "ao Bordazul"], [/À Búzios Lanchas/g, "Ao Bordazul"],
    [/(^|[\s(“"'>])a Búzios Lanchas/g, "$1o Bordazul"], [/(^|[\s(“"'>])A Búzios Lanchas/g, "$1O Bordazul"],
    [/BÚZIOS LANCHAS/g, "BORDAZUL"], [/Búzios Lanchas/g, "Bordazul"], [/Buzios Lanchas/g, "Bordazul"],
    [/(www\.)?lanchaembuzios\.com\.br/g, "bordazul.com.br"]
  ];
  function troca(s){
    if(!s || (s.indexOf("anchas") < 0 && s.indexOf("lanchaembuzios") < 0)) return s;
    for(var i = 0; i < R.length; i++) s = s.replace(R[i][0], R[i][1]);
    return s;
  }
  window.MARCA_TROCA = troca;
  /* mensagem pronta do WhatsApp (wa.me/...?text=) também com o nome do Bordazul */
  function zap(u){
    if(!u || !/wa\.me|whatsapp\.com/.test(u)) return u;
    return u.replace(/([?&]text=)([^&#]*)/, function(m, k, t){ try{ var x = decodeURIComponent(t.replace(/\+/g, " ")), y = troca(x); return y === x ? m : k + encodeURIComponent(y); }catch(e){ return m; } });
  }
  var abre = window.open;
  window.open = function(u){ var a = [].slice.call(arguments); if(typeof u === "string") a[0] = zap(u); return abre.apply(window, a); };
  var ATTR = ["placeholder", "title", "aria-label", "alt", "content"];
  /* endereços das páginas de Búzios ganham o /buzios na frente; /login/, /pagar/, /img/ etc. ficam iguais */
  var B = window.MARCA_BASE;
  function caminho(a){
    if(a.id === "logo" || a.hasAttribute("data-bz-home")) return;
    var v = a.getAttribute("href");
    if(v && v.charAt(0) !== "/"){ var z = zap(v); if(z !== v) a.setAttribute("href", z); return; }
    if(!v || v.charAt(0) !== "/" || v.indexOf(B + "/") === 0 || v === B) return;
    if(/^\/(#|\?|$|lancha\/|en(\/|$)|es(\/|$))/.test(v)) a.setAttribute("href", B + v);
  }
  function no(n){
    if(n.nodeType === 3){ var t = troca(n.nodeValue); if(t !== n.nodeValue) n.nodeValue = t; return; }
    if(n.nodeType !== 1) return;
    var tag = n.tagName;
    if(tag === "SCRIPT" || tag === "STYLE" || tag === "TEXTAREA") return;
    if(tag === "svg" && !n.classList.contains("bz-logo") && n.parentNode && n.parentNode.classList && n.parentNode.classList.contains("logo")){
      n.insertAdjacentHTML("afterend", LOGO); n.remove(); return;
    }
    for(var i = 0; i < ATTR.length; i++){ var v = n.getAttribute && n.getAttribute(ATTR[i]); if(v){ var t2 = troca(v); if(t2 !== v) n.setAttribute(ATTR[i], t2); } }
    if(tag === "A") caminho(n);
    if(tag === "IMG" && /\/(login\/icon-|apple-touch-icon)/.test(n.getAttribute("src") || "")) n.setAttribute("src", "/favicon.svg");
    if(tag === "INPUT" && (n.type === "button" || n.type === "submit") && n.value){ var t3 = troca(n.value); if(t3 !== n.value) n.value = t3; }
    for(var c = n.firstChild; c; c = c.nextSibling) no(c);
  }
  function titulo(){ var t = troca(d.title); if(t !== d.title) d.title = t; }
  var mo = new MutationObserver(function(L){
    for(var i = 0; i < L.length; i++){
      var m = L[i];
      if(m.type === "characterData") no(m.target);
      else if(m.type === "attributes") no(m.target);
      else for(var j = 0; j < m.addedNodes.length; j++) no(m.addedNodes[j]);
    }
    titulo();
  });
  mo.observe(de, {childList: true, subtree: true, characterData: true, attributes: true, attributeFilter: ATTR.concat(["href", "src"])});
  /* ícone da aba e da tela inicial */
  function icone(){
    var q = d.querySelectorAll('link[rel~="icon"],link[rel="apple-touch-icon"],link[rel="apple-touch-icon-precomposed"]');
    for(var i = 0; i < q.length; i++) q[i].remove();
    var l = d.createElement("link"); l.rel = "icon"; l.type = "image/svg+xml"; l.href = "/favicon.svg"; d.head.appendChild(l);
    var mt = d.querySelector('meta[name="theme-color"]'); if(mt) mt.setAttribute("content", "#071c35");
  }
  if(d.readyState === "loading") d.addEventListener("DOMContentLoaded", function(){ icone(); no(d.body); titulo(); });
  else { icone(); no(d.body); titulo(); }
})();
