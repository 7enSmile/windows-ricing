import * as zebar from './zebar.mjs';
import { setupWarmPanel } from './panel-warm.js';

const BACKEND = '{{USER_HOME_ESCAPED}}\\.config\\komorebi-omarchy\\Bar-Backend.ps1';
const WINKEY_GUARD = '{{USER_HOME_ESCAPED}}\\.config\\komorebi-omarchy\\Komorebi-WinKeyGuard.exe';
const POWERSHELL = 'powershell.exe';
const $ = id => document.getElementById(id);

const POWER_GLYPH = '\u{F011}';
const ACTIONS = [
  {
    id: 'lock', label: 'Заблокировать', hint: 'Быстро заблокировать экран', glyph: '\u{F023}',
    confirm: false,
  },
  {
    id: 'sleep', label: 'Спящий режим', hint: 'Приостановить работу до пробуждения', glyph: '\u{F186}',
    confirm: false,
  },
  {
    id: 'signout', label: 'Выйти из системы', hint: 'Завершить сеанс пользователя', glyph: '\u{F08B}',
    confirm: 'Выйти из учётной записи? Несохранённые данные могут быть потеряны.', button: 'Выйти',
  },
  {
    id: 'restart', label: 'Перезагрузить', hint: 'Перезапустить компьютер', glyph: '\u{F01E}',
    confirm: 'Перезагрузить компьютер? Несохранённые данные могут быть потеряны.', button: 'Перезагрузить',
  },
  {
    id: 'shutdown', label: 'Завершить работу', hint: 'Выключить компьютер', glyph: POWER_GLYPH,
    confirm: 'Завершить работу компьютера? Несохранённые данные могут быть потеряны.', button: 'Выключить',
  },
];

let busy = false;
let pending = null;
let blurCloseArmed = false;
let panelLifecycle = null;
setTimeout(() => { blurCloseArmed = true; }, 800);

function closePanel() {
  if (panelLifecycle) panelLifecycle.closePanel();
  else { try { zebar.currentWidget().window.tauri.close(); } catch { } }
}

function showStatus(text, kind = '') {
  const el = $('status');
  el.textContent = text || '';
  el.className = 'message' + (text ? '' : ' hidden') + (kind ? ' ' + kind : '');
}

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

function renderActions() {
  const box = $('actions');
  box.replaceChildren();
  for (const action of ACTIONS) {
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'row power-row' + (busy ? ' busy' : '');
    button.dataset.action = action.id;
    button.disabled = busy;

    const glyph = document.createElement('span');
    glyph.className = 'glyph';
    glyph.textContent = action.glyph;
    button.append(glyph);

    const name = document.createElement('span');
    name.className = 'name';
    name.textContent = action.label;
    const small = document.createElement('small');
    small.textContent = action.hint;
    name.append(small);
    button.append(name);

    button.onclick = () => chooseAction(action);
    box.append(button);
  }
}

function chooseAction(action) {
  if (busy) return;
  if (action.confirm) {
    pending = action;
    $('confirmText').textContent = action.confirm;
    $('proceed').textContent = action.button;
    $('confirm').classList.remove('hidden');
    $('cancel').focus();
  } else {
    perform(action);
  }
}

function cancelConfirmation() {
  pending = null;
  $('confirm').classList.add('hidden');
}

async function perform(action) {
  if (busy) return;
  busy = true;
  cancelConfirmation();
  showStatus(`${action.label}…`);
  renderActions();
  try {
    let completed = false;
    try {
      await guardExec('power', action.id);
      completed = true;
    } catch (fastError) {
      console.error('Fast power action failed:', fastError);
      const result = await backend('-Action', 'power-' + action.id);
      completed = !!(result && result.ok);
    }
    if (!completed) {
      busy = false;
      showStatus('Не удалось выполнить действие.', 'error');
      renderActions();
    }
  } catch (err) {
    busy = false;
    showStatus('Не удалось выполнить действие.', 'error');
    renderActions();
    console.error(err);
  }
}

$('cancel').onclick = cancelConfirmation;
$('proceed').onclick = () => { if (pending) perform(pending); };
$('heroMark').textContent = POWER_GLYPH;

document.addEventListener('mousedown', event => {
  if (!$('panel').contains(event.target)) closePanel();
});
window.addEventListener('blur', () => {
  setTimeout(() => { if (blurCloseArmed && !document.hasFocus()) closePanel(); }, 160);
});
window.addEventListener('keydown', event => {
  if (event.key === 'Escape') {
    event.preventDefault();
    if (pending) cancelConfirmation(); else closePanel();
  }
});

panelLifecycle = setupWarmPanel(zebar, 'power-panel', {
  onShow() {
    busy = false;
    pending = null;
    $('confirm').classList.add('hidden');
    showStatus('');
    renderActions();
  },
  onHide() {
    busy = false;
    pending = null;
    $('confirm').classList.add('hidden');
    showStatus('');
  },
});
