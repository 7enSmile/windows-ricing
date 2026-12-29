import * as zebar from './zebar.mjs';
import { setupWarmPanel } from './panel-warm.js';

const BACKEND = '{{USER_HOME_ESCAPED}}\\.config\\komorebi-omarchy\\Bar-Backend.ps1';
const WINKEY_GUARD = '{{USER_HOME_ESCAPED}}\\.config\\komorebi-omarchy\\Komorebi-WinKeyGuard.exe';
const POWERSHELL = 'powershell.exe';
const $ = id => document.getElementById(id);

const GLYPH = {
  speaker: ['\u{F0581}', '\u{F057F}', '\u{F0580}', '\u{F057E}'],
  mute: '\u{F075F}',
  headphones: '\u{F02CB}',
  check: '\u{F012C}',
};

let provider = null;
let out = null;
let dragging = false;
let busy = false;
let status = { text: '', kind: '' };
let lastOutputsSignature = '';
let wantVolume = null;
let volumeFrame = 0;
let blurCloseArmed = false;
let panelLifecycle = null;
setTimeout(() => { blurCloseArmed = true; }, 800);

function startAudioProvider() {
  if (provider) return;
  const next = zebar.createProvider({ type: 'audio' });
  provider = next;
  next.onOutput(output => {
    if (provider !== next) return;
    out = output;
    render();
  });
  next.onError(error => {
    if (provider !== next) return;
    showStatus('Не удалось получить данные звука.', 'error');
    console.error(error);
  });
}

function stopAudioProvider() {
  const old = provider;
  if (!old) return;
  provider = null;
  try { Promise.resolve(old.stop()).catch(() => { }); }
  catch { }
}

function closePanel() {
  if (panelLifecycle) panelLifecycle.closePanel();
  else { try { zebar.currentWidget().window.tauri.close(); } catch { } }
}

function showStatus(text, kind = '') {
  status = { text, kind };
  const el = $('status');
  el.textContent = text || '';
  el.className = 'message' + (text ? '' : ' hidden') + (kind ? ' ' + kind : '');
}

function speakerGlyph(volume, muted) {
  if (muted || volume === 0) return GLYPH.mute;
  return GLYPH.speaker[volume < 34 ? 1 : volume < 67 ? 2 : 3];
}

function deviceGlyph(name) {
  return /head|науш|гарнитур|airpod|buds|wh-|headset/i.test(name || '') ? GLYPH.headphones : GLYPH.speaker[2];
}

function renderOutputs(devices, current) {
  const signature = JSON.stringify(devices.map(device => [device.deviceId, device.name, device.deviceId === current?.deviceId]));
  if (signature === lastOutputsSignature) return;
  lastOutputsSignature = signature;
  const box = $('outputs');
  box.replaceChildren();
  $('outputCount').textContent = devices.length ? `${devices.length} доступно` : '';
  if (!devices.length) {
    const empty = document.createElement('div');
    empty.className = 'empty';
    empty.textContent = 'Активных устройств вывода не найдено.';
    box.append(empty);
    return;
  }
  for (const device of devices) {
    const selected = device.deviceId === current?.deviceId;
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'row' + (selected ? ' on' : '') + (busy ? ' busy' : '');
    button.title = selected ? 'Устройство вывода по умолчанию' : 'Сделать устройством вывода по умолчанию';

    const glyph = document.createElement('span');
    glyph.className = 'glyph';
    glyph.textContent = deviceGlyph(device.name);
    button.append(glyph);

    const name = document.createElement('span');
    name.className = 'name';
    name.textContent = device.name || 'Устройство вывода';
    const small = document.createElement('small');
    small.textContent = selected ? `По умолчанию · ${Math.round(device.volume || 0)}%${device.isMuted ? ' · выключен' : ''}` : 'Нажмите, чтобы переключить звук сюда';
    name.append(small);
    button.append(name);

    const side = document.createElement('span');
    side.className = 'side';
    side.textContent = selected ? GLYPH.check : '';
    button.append(side);
    button.onclick = () => switchOutput(device);
    box.append(button);
  }
}

function render() {
  const dev = out && out.defaultPlaybackDevice;
  const volume = dev ? Math.round(dev.volume || 0) : 0;
  const muted = !!(dev && dev.isMuted);

  $('heroMark').textContent = dev ? speakerGlyph(volume, muted) : GLYPH.mute;
  $('heroMark').classList.toggle('off', !dev || muted);
  $('title').textContent = dev ? dev.name : 'Нет устройства вывода';
  $('meta').textContent = dev
    ? (muted ? 'Звук выключен' : `Громкость ${volume}% · вывод звука`)
    : 'Подключите колонки или наушники';

  const mute = $('mute');
  mute.textContent = GLYPH.mute;
  mute.classList.toggle('off', !dev || muted);
  mute.disabled = !dev;
  mute.title = muted ? 'Включить звук (m)' : 'Выключить звук (m)';

  const slider = $('volume');
  slider.disabled = !dev;
  if (!dragging) {
    slider.value = String(volume);
    slider.style.setProperty('--fill', `${volume}%`);
  }
  $('volumeValue').textContent = dev ? (muted ? 'Выкл' : `${volume}%`) : '';

  renderOutputs(Array.isArray(out?.playbackDevices) ? out.playbackDevices : [], dev);
}

function setMaster(value) {
  wantVolume = Math.max(0, Math.min(100, Math.round(value)));
  volumeFrame ||= requestAnimationFrame(() => {
    volumeFrame = 0;
    const dev = out && out.defaultPlaybackDevice;
    if (!dev) return;
    if (!provider) return;
    provider.output.setVolume(wantVolume, { deviceId: dev.deviceId });
    if (dev.isMuted && wantVolume > 0) provider.output.setMute(false, { deviceId: dev.deviceId });
  });
}

const toggleMute = () => {
  const dev = out && out.defaultPlaybackDevice;
  if (dev && provider) provider.output.setMute(!dev.isMuted, { deviceId: dev.deviceId });
};

async function backend(...args) {
  const result = await zebar.shellExec(POWERSHELL, [
    '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', BACKEND, ...args,
  ]);
  if (!result || !result.success) throw new Error((result && (result.stderr || result.stdout)) || 'backend error');
  const output = (result.stdout || '').trim();
  return output ? JSON.parse(output) : null;
}

async function guardExec(...args) {
  const result = await zebar.shellExec(WINKEY_GUARD, args.map(String));
  if (!result || !result.success) {
    throw new Error((result && (result.stderr || result.stdout)) || 'WinKeyGuard action failed');
  }
}

async function switchOutput(device) {
  if (busy || device.deviceId === out?.defaultPlaybackDevice?.deviceId) return;
  busy = true;
  showStatus(`Переключение вывода на «${device.name}»…`);
  render();
  try {
    let switched = false;
    try {
      await guardExec('audio-default', device.deviceId);
      switched = true;
    } catch (fastError) {
      console.error('Fast audio-default action failed:', fastError);
      const result = await backend('-Action', 'audio-default', '-DeviceId', device.deviceId);
      switched = !!(result && result.ok);
    }
    if (!switched) {
      showStatus('Не удалось переключить устройство вывода.', 'error');
    } else {
      showStatus(`Вывод переключён на «${device.name}».`, 'good');
      await new Promise(resolve => setTimeout(resolve, 450));
      if (provider) await provider.restart();
    }
  } catch (err) {
    showStatus('Не удалось переключить устройство вывода.', 'error');
    console.error(err);
  } finally {
    busy = false;
    render();
  }
}

$('mute').onclick = toggleMute;
$('volume').addEventListener('input', event => {
  dragging = true;
  const value = Number(event.target.value);
  event.target.style.setProperty('--fill', `${value}%`);
  $('volumeValue').textContent = `${value}%`;
  setMaster(value);
});
$('volume').addEventListener('change', () => { dragging = false; });
$('panel').addEventListener('wheel', event => {
  const dev = out && out.defaultPlaybackDevice;
  if (!dev) return;
  event.preventDefault();
  setMaster(Math.round(dev.volume || 0) + (event.deltaY < 0 ? 5 : -5));
}, { passive: false });

document.addEventListener('mousedown', event => {
  if (!$('panel').contains(event.target)) closePanel();
});
window.addEventListener('blur', () => {
  setTimeout(() => { if (blurCloseArmed && !document.hasFocus()) closePanel(); }, 160);
});
window.addEventListener('keydown', event => {
  const key = event.key.length === 1 ? event.key.toLowerCase() : event.key;
  if (key === 'Escape') {
    event.preventDefault();
    closePanel();
  } else if (key === 'm' && document.activeElement !== $('volume')) {
    event.preventDefault();
    toggleMute();
  }
});

panelLifecycle = setupWarmPanel(zebar, 'audio-panel', {
  onShow() {
    dragging = false;
    showStatus('');
    startAudioProvider();
    render();
  },
  onHide() {
    stopAudioProvider();
    dragging = false;
    showStatus('');
  },
});
