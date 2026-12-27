import * as zebar from './zebar.mjs';

const BACKEND = '{{USER_HOME_ESCAPED}}\\.config\\komorebi-omarchy\\Bar-Backend.ps1';
const POWERSHELL = 'powershell.exe';
const $ = id => document.getElementById(id);

const GLYPH = {
  wifi: '\u{F05A9}',
  offline: '\u{F05AA}',
  lock: '\u{F033E}',
  check: '\u{F012C}',
  bars: ['\u{F091F}', '\u{F0922}', '\u{F0925}', '\u{F0928}'],
};

let state = null;
let busy = false;
let refreshing = false;
let pendingNetwork = null;
let status = { text: '', kind: '' };
let refreshTimer = 0;
let blurCloseArmed = false;
setTimeout(() => { blurCloseArmed = true; }, 800);

function closePanel() {
  try { zebar.currentWidget().window.tauri.close(); } catch { }
}

async function backend(...args) {
  const result = await zebar.shellExec(POWERSHELL, [
    '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', BACKEND, ...args,
  ]);
  if (!result || !result.success) throw new Error((result && (result.stderr || result.stdout)) || 'backend error');
  const output = (result.stdout || '').trim();
  return output ? JSON.parse(output) : null;
}

const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));

function errorText(code) {
  const messages = {
    'password required': 'Введите пароль.',
    'network is out of range': 'Сеть сейчас не в зоне действия.',
    'enterprise networks are not supported in this panel': 'Корпоративные сети требуют отдельной настройки.',
    'Windows rejected the Wi-Fi profile': 'Windows отклонил параметры этой сети.',
  };
  return messages[code] || code || 'Не удалось подключиться.';
}

function showStatus(text, kind = '') {
  status = { text, kind };
  renderStatus();
}

function renderStatus() {
  const el = $('status');
  el.textContent = status.text || '';
  el.className = 'message' + (status.text ? '' : ' hidden') + (status.kind ? ' ' + status.kind : '');
}

function secureLabel(net) {
  if (!net.secured) return 'Открытая сеть';
  if (net.authentication) return net.authentication.replace('-Personal', ' Personal');
  return 'Защищённая сеть';
}

function render() {
  const s = state || {};
  const on = !!s.on;
  const connected = on && !!s.connected;
  const present = !!s.present;

  $('heroMark').textContent = on ? GLYPH.wifi : GLYPH.offline;
  $('heroMark').classList.toggle('off', !on);
  $('title').textContent = !present ? 'Wi-Fi не найден' : !on ? 'Wi-Fi выключен' : connected ? s.ssid : 'Wi-Fi включён';
  const meta = [];
  if (connected) {
    if (s.signal) meta.push(`Сигнал ${s.signal}%`);
    if (s.band) meta.push(s.band);
    if (s.ipv4) meta.push(s.ipv4);
  } else if (present) {
    meta.push(on ? 'Нет подключения' : 'Включите переключателем');
  }
  $('meta').textContent = meta.join(' · ') || (present ? 'Проверка сети…' : 'Адаптер не обнаружен');

  const radio = $('radio');
  radio.classList.toggle('hidden', !present);
  radio.classList.toggle('on', on);
  radio.classList.toggle('busy', busy);
  radio.setAttribute('aria-checked', String(on));
  radio.title = on ? 'Выключить Wi-Fi' : 'Включить Wi-Fi';

  const box = $('networks');
  box.replaceChildren();
  const networks = Array.isArray(s.networks) ? s.networks : [];
  $('count').textContent = on ? (networks.length ? `${networks.length} в зоне действия` : '') : '';

  if (!present) {
    const empty = document.createElement('div');
    empty.className = 'empty';
    empty.textContent = 'На этом компьютере не найден Wi‑Fi адаптер.';
    box.append(empty);
    return;
  }
  if (!on) {
    const empty = document.createElement('div');
    empty.className = 'empty';
    empty.textContent = 'Wi‑Fi выключен. Включите его переключателем — список сетей появится здесь же.';
    box.append(empty);
    return;
  }
  if (!networks.length) {
    const empty = document.createElement('div');
    empty.className = 'empty';
    empty.textContent = 'Сети не найдены. Нажмите r или подождите несколько секунд.';
    box.append(empty);
    return;
  }

  for (const net of networks) {
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'row' + (net.connected ? ' on' : '') + (busy ? ' busy' : '');
    button.title = net.connected ? 'Текущее подключение' : net.known ? 'Подключиться к сохранённой сети' : 'Подключиться к сети';

    const glyph = document.createElement('span');
    glyph.className = 'glyph';
    glyph.textContent = GLYPH.bars[Math.max(0, Math.min(3, Math.floor((net.signal || 0) / 26)))];
    button.append(glyph);

    const name = document.createElement('span');
    name.className = 'name';
    name.textContent = net.ssid;
    const small = document.createElement('small');
    small.textContent = net.connected ? 'Подключено' : net.known ? 'Сохранённая сеть' : secureLabel(net);
    name.append(small);
    button.append(name);

    const side = document.createElement('span');
    side.className = 'side';
    side.textContent = net.connected ? GLYPH.check : net.secured ? GLYPH.lock : '';
    button.append(side);
    button.onclick = () => chooseNetwork(net);
    box.append(button);
  }
}

function showPasswordForm(net) {
  pendingNetwork = net;
  $('passwordTitle').textContent = `Пароль для «${net.ssid}»`;
  $('passwordHint').textContent = `${secureLabel(net)} · пароль не сохраняется в панели`;
  $('password').value = '';
  $('passwordForm').classList.remove('hidden');
  $('password').focus();
}

function hidePasswordForm() {
  pendingNetwork = null;
  $('password').value = '';
  $('passwordForm').classList.add('hidden');
}

function chooseNetwork(net) {
  if (busy || net.connected) return;
  if (net.known || !net.secured) {
    hidePasswordForm();
    connect(net.ssid, '');
  } else {
    showPasswordForm(net);
  }
}

async function refresh() {
  if (refreshing || busy) return;
  refreshing = true;
  try {
    state = await backend('-Action', 'wifi-state');
    render();
  } catch (err) {
    showStatus('Не удалось получить состояние Wi-Fi. Нажмите r для повтора.', 'error');
    console.error(err);
  } finally {
    refreshing = false;
  }
}

async function refreshSoon(ms) {
  clearTimeout(refreshTimer);
  refreshTimer = setTimeout(refresh, ms);
}

async function connect(ssid, password) {
  if (busy) return;
  busy = true;
  hidePasswordForm();
  showStatus(`Подключение к «${ssid}»…`);
  render();
  try {
    const result = await backend('-Action', 'wifi-connect', '-Ssid', ssid, '-Password', password);
    if (!result || !result.ok) {
      busy = false;
      showStatus(errorText(result && result.error), 'error');
      render();
      return;
    }
    let connected = false;
    for (let attempt = 0; attempt < 15; attempt++) {
      await sleep(700);
      const next = await backend('-Action', 'wifi-state');
      state = next;
      if (next && next.connected && next.ssid === ssid) {
        connected = true;
        break;
      }
    }
    busy = false;
    if (connected) {
      showStatus(`Подключено к «${ssid}».`, 'good');
    } else {
      showStatus(`Не удалось подключиться к «${ssid}». Проверьте пароль и сигнал сети.`, 'error');
    }
    render();
  } catch (err) {
    busy = false;
    showStatus('Ошибка подключения. Попробуйте ещё раз.', 'error');
    render();
    console.error(err);
  }
}

async function toggleRadio() {
  if (busy || !state || !state.present) return;
  busy = true;
  const wasOn = state.on;
  hidePasswordForm();
  showStatus(wasOn ? 'Выключение Wi-Fi…' : 'Включение Wi-Fi…');
  render();
  try {
    const next = await backend('-Action', 'wifi-toggle');
    state = next;
    showStatus(next.on ? 'Wi-Fi включён.' : 'Wi-Fi выключен.', 'good');
    await refreshSoon(next.on ? 700 : 100);
  } catch (err) {
    showStatus('Не удалось переключить Wi-Fi.', 'error');
    console.error(err);
  } finally {
    busy = false;
    render();
  }
}

$('radio').onclick = toggleRadio;
$('passwordForm').onsubmit = event => {
  event.preventDefault();
  if (!pendingNetwork || busy) return;
  const password = $('password').value;
  if (!password) {
    $('passwordHint').textContent = 'Введите пароль, чтобы подключиться.';
    $('password').focus();
    return;
  }
  connect(pendingNetwork.ssid, password);
};

document.addEventListener('mousedown', event => {
  if (!$('panel').contains(event.target)) closePanel();
});
window.addEventListener('blur', () => {
  setTimeout(() => { if (blurCloseArmed && !document.hasFocus()) closePanel(); }, 160);
});
window.addEventListener('keydown', event => {
  if (event.key === 'Escape') {
    event.preventDefault();
    closePanel();
  } else if (event.key.toLowerCase() === 'r' && document.activeElement !== $('password')) {
    event.preventDefault();
    showStatus('Обновление списка сетей…');
    refresh().then(() => { if (status.text === 'Обновление списка сетей…') showStatus(''); });
  }
});

refresh().then(() => {
  requestAnimationFrame(() => document.body.classList.add('shown'));
});
setInterval(() => { if (!busy) refresh(); }, 5000);
