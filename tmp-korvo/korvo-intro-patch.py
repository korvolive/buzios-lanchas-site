#!/usr/bin/env python3
"""Adiciona a abertura do corvo voando no topo da landing KORVO.
Uso: python3 korvo-intro-patch.py /root/buzios/forex/korvo/site/index.html
Faz backup index.html.ANTES-INTRO-20261129 antes de gravar. Idempotente."""
import sys, shutil, pathlib
p = pathlib.Path(sys.argv[1]); s = p.read_text(encoding='utf-8')
if 'id="heroIntro"' in s:
    print('ja aplicado'); sys.exit(0)
css_old = '.hero-media{position:absolute;inset:0}'
css_new = css_old + '\n.hero-media #heroIntro{position:absolute;inset:0;transition:opacity .6s ease}\n.hero-media #heroIntro.fim{opacity:0}'
vid_old = '<source src="assets/hero.mp4" type="video/mp4">\n      </video>'
vid_new = vid_old + '''
      <video id="heroIntro" src="assets/hero-intro.mp4" autoplay muted playsinline preload="auto" poster="assets/hero-intro-poster.jpg" aria-hidden="true"></video>
      <script>
      (function(){var i=document.getElementById('heroIntro'),v=document.getElementById('heroVideo');if(!i||!v)return;
        if(window.matchMedia('(prefers-reduced-motion: reduce)').matches){i.parentNode.removeChild(i);return}
        try{v.pause();v.currentTime=0}catch(e){}
        function fim(){if(i.getAttribute('data-f'))return;i.setAttribute('data-f','1');
          try{v.currentTime=0}catch(e){}var p=v.play();if(p&&p.catch)p.catch(function(){});
          i.className='fim';setTimeout(function(){if(i.parentNode)i.parentNode.removeChild(i)},800)}
        i.addEventListener('ended',fim);i.addEventListener('error',fim);
        setTimeout(function(){if(i.paused&&i.currentTime<0.1)fim()},2500);
        setTimeout(fim,9000);
      })();
      </script>'''
for a in (css_old, vid_old):
    if s.count(a) != 1:
        print('ERRO: trecho nao encontrado exatamente 1 vez:', a[:60]); sys.exit(1)
s = s.replace(css_old, css_new, 1).replace(vid_old, vid_new, 1)
shutil.copy2(p, str(p) + '.ANTES-INTRO-20261129')
p.write_text(s, encoding='utf-8'); print('ok')
