// Shared lifecycle for topbar panels. A panel stays alive after first use and
// hides instead of closing, so the next opening does not cold-start a WebView.
// The bar asks for it with a short-lived localStorage request; the standard
// cross-window `storage` event wakes the hidden panel immediately.
const REQUEST_PREFIX = 'komorebi-omarchy.panel-request.';
const READY_PREFIX = 'komorebi-omarchy.panel-ready.';

function requestKey(panelName) {
  return `${REQUEST_PREFIX}${panelName}.v1`;
}

export function setupWarmPanel(zebar, panelName, hooks = {}) {
  const widget = zebar.currentWidget();
  const tauriWindow = widget.tauriWindow || widget.window.tauri;
  const key = requestKey(panelName);
  let visible = false;
  let lastNonce = '';

  async function showPanel() {
    if (visible) return;
    visible = true;
    try { if (hooks.onShow) hooks.onShow(); } catch (err) { console.error(err); }
    try {
      await tauriWindow.show();
      await tauriWindow.setFocus();
    } catch (err) {
      console.error('Could not show warm panel:', err);
    }
    requestAnimationFrame(() => { if (visible) document.body.classList.add('shown'); });
  }

  function closePanel() {
    if (!visible) return;
    visible = false;
    document.body.classList.remove('shown');
    try { if (hooks.onHide) hooks.onHide(); } catch (err) { console.error(err); }
    Promise.resolve(tauriWindow.hide()).catch(err => console.error('Could not hide warm panel:', err));
  }

  function consumeRequest(raw) {
    let request;
    try { request = JSON.parse(raw); } catch { return false; }
    if (!request || request.name !== panelName || typeof request.nonce !== 'string' ||
        request.nonce === lastNonce) return false;
    const age = Date.now() - Number(request.at);
    if (!Number.isFinite(age) || age < -1000 || age > 10000) return false;
    lastNonce = request.nonce;
    try {
      if (localStorage.getItem(key) === raw) localStorage.removeItem(key);
    } catch { }
    return true;
  }

  window.addEventListener('storage', event => {
    if (event.key !== key || !event.newValue) return;
    if (consumeRequest(event.newValue)) void showPanel();
  });

  let initial = null;
  try { initial = localStorage.getItem(key); } catch { }
  if (initial && consumeRequest(initial)) {
    void showPanel();
  } else {
    // Prewarmed panels are created at login, but must stay invisible until
    // the bar sends a request. Their content is already transparent via CSS.
    Promise.resolve(tauriWindow.hide()).catch(() => { }).finally(() => {
      try { localStorage.setItem(`${READY_PREFIX}${panelName}.v1`, String(Date.now())); } catch { }
    });
  }

  return { showPanel, closePanel, isVisible: () => visible };
}
