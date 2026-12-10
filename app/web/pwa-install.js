// iOS has a manual Share > Add to Home Screen flow. Do not simulate an install prompt.
(() => {
  const ios = /iPhone|iPad|iPod/.test(navigator.userAgent) ||
    (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
  if (!ios) return;

  const banner = document.getElementById('capy-install');
  const dialog = document.getElementById('capy-install-dialog');
  const standalone = matchMedia('(display-mode: standalone)');
  const fullscreen = matchMedia('(display-mode: fullscreen)');
  const dismissedKey = 'capy.install.dismissed';
  let dismissed = false;
  let ready = !document.getElementById('splash');
  try { dismissed = sessionStorage.getItem(dismissedKey) === '1'; } catch { /* Storage is optional. */ }

  const spanish = /^es\b/i.test(navigator.language);
  if (spanish) {
    const text = {
      'capy-install-open': 'Instalar Capy TV',
      'capy-install-title': 'Capy TV en tu pantalla de inicio',
      'capy-install-intro': 'Abre esta web en Safari y sigue estos pasos:',
      'capy-install-step-share': 'Pulsa Compartir (el cuadrado con una flecha hacia arriba). Puede estar dentro del menú de Safari.',
      'capy-install-step-home': 'Elige Añadir a pantalla de inicio.',
      'capy-install-step-add': 'Deja activado Abrir como app web si aparece y pulsa Añadir.',
      'capy-install-note': 'La próxima vez, abre Capy TV desde su icono. Necesitas internet para ver contenido.',
      'capy-install-close': 'Entendido',
    };
    for (const [id, value] of Object.entries(text)) document.getElementById(id).textContent = value;
    banner.setAttribute('aria-label', 'Instalar Capy TV');
    document.getElementById('capy-install-dismiss').setAttribute('aria-label', 'Ocultar sugerencia de instalación');
  }
  banner.lang = dialog.lang = spanish ? 'es' : 'en';

  function update() {
    const installed = navigator.standalone === true || standalone.matches || fullscreen.matches;
    banner.hidden = !ready || installed || dismissed || !!document.fullscreenElement;
    if (installed && dialog.open) dialog.close();
  }

  document.getElementById('capy-install-open').addEventListener('click', () => dialog.showModal());
  document.getElementById('capy-install-dismiss').addEventListener('click', () => {
    dismissed = true;
    try { sessionStorage.setItem(dismissedKey, '1'); } catch { /* Storage is optional. */ }
    update();
  });
  window.addEventListener('capy-ready', () => { ready = true; update(); });
  window.addEventListener('pageshow', update);
  document.addEventListener('fullscreenchange', update);
  standalone.addEventListener('change', update);
  fullscreen.addEventListener('change', update);
  update();
})();
