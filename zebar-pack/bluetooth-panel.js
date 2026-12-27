import * as zebar from './zebar.mjs';

const BACKEND = '{{USER_HOME_ESCAPED}}\\.config\\komorebi-omarchy\\Bar-Backend.ps1';
const POWERSHELL = 'powershell.exe';
const $ = id => document.getElementById(id);

const GLYPH = {
  on: '\u{F00AF}',
  off: '\u{F00B2}',
  check: '\u{F012C}',
};

let state = null;
let busy = false;
let refreshing = false;
let refreshTimer = 0;
let status = { text: '', kind: '' };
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

function showStatus(text, kind = '') {
  status = { text, kind };
  const el = $('status');
  el.textContent = text || '';
  el.className = 'message' + (text ? '' : ' hidden') + (kind ? ' ' + kind : '');
}

function render() {
  const s = state || {};
  const present = !!s.present;
  const on = present && !!s.on;
  const devices = Array.isArray(s.devices) ? s.devices : [];
  const connected = devices.filter(device => device.connected);

  $('heroMark').textContent = on ? GLYPH.on : GLYPH.off;
  $('heroMark').classList.toggle('off', !on);
  $('title').textContent = !present ? 'Bluetooth не найден' : on ? 'Bluetooth' : 'Bluetooth выключен';
  $('meta').textContent = !present
    ? 'Адаптер не обнаружен'
    : !on
      ? 'Включите переключателем'
      : connected.length
        ? 'Подключено: ' + connected.map(device => device.name).join(', ')
        : 'Нет подключённых устройств';

  const radio = $('radio');
  radio.classList.toggle('hidden', !present);
  radio.classList.toggle('on', on);
  radio.classList.toggle('busy', busy);
  radio.setAttribute('aria-checked', String(on));
  radio.title = on ? 'Выключить Bluetooth' : 'Включить Bluetooth';

  const box = $('devices');
  box.replaceChildren();
  $('count').textContent = on && devices.length ? `${devices.length} сопряжено` : '';

  if (!present) {
    const empty = document.createElement('div');
    empty.className = 'empty';
    empty.textContent = 'На этом компьютере не найден Bluetooth адаптер.';
    box.append(empty);
    return;
  }
  if (!on) {
    const empty = document.createElement('div');
    empty.className = 'empty';
    empty.textContent = 'Bluetooth выключен. Включите его переключателем — список устройств появится здесь же.';
    box.append(empty);
    return;
  }
  if (!devices.length) {
    const empty = document.createElement('div');
    empty.className = 'empty';
    empty.textContent = 'Сопряжённых устройств пока нет.';
    box.append(empty);
    return;
  }

  for (const device of devices) {
    const row = document.createElement('div');
    row.className = 'row' + (device.connected ? ' on' : '');
    row.title = device.connected ? 'Устройство подключено' : 'Устройство сопряжено, но не подключено';

    const glyph = document.createElement('span');
    glyph.className = 'glyph';
    glyph.textContent = GLYPH.on;
    row.append(glyph);

    const name = document.createElement('span');
    name.className = 'name';
    name.textContent = device.name;
    const small = document.createElement('small');
    small.textContent = device.connected ? 'Подключено' : 'Сопряжено';
    name.append(small);
    row.append(name);

    const side = document.createElement('span');
    side.className = 'side';
    side.textContent = device.connected ? GLYPH.check : '';
    row.append(side);
    box.append(row);
  }
}

async function refresh() {
  if (refreshing || busy) return;
  refreshing = true;
  try {
    state = await backend('-Action', 'bluetooth-devices');
    render();
  } catch (err) {
    showStatus('Не удалось получить состояние Bluetooth. Нажмите r для повтора.', 'error');
    console.error(err);
  } finally {
    refreshing = false;
  }
}

async function toggleRadio() {
  if (busy || !state || !state.present) return;
  busy = true;
  const wasOn = state.on;
  showStatus(wasOn ? 'Выключение Bluetooth…' : 'Включение Bluetooth…');
  render();
  try {
    const next = await backend('-Action', 'bluetooth-toggle');
    if (next && typeof next.on === 'boolean') state = next;
    showStatus(state.on ? 'Bluetooth включён.' : 'Bluetooth выключен.', 'good');
    clearTimeout(refreshTimer);
    refreshTimer = setTimeout(refresh, 1000);
  } catch (err) {
    showStatus('Не удалось переключить Bluetooth.', 'error');
    console.error(err);
  } finally {
    busy = false;
    render();
  }
}

$('radio').onclick = toggleRadio;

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
  } else if (event.key.toLowerCase() === 'r') {
    event.preventDefault();
    showStatus('Обновление списка устройств…');
    refresh().then(() => { if (status.text === 'Обновление списка устройств…') showStatus(''); });
  }
});

refresh().then(() => {
  requestAnimationFrame(() => document.body.classList.add('shown'));
});
setInterval(() => { if (!busy) refresh(); }, 6000);
