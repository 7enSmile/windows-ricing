import * as zebar from './zebar.mjs';

const BACKEND = '{{USER_HOME_ESCAPED}}\\.config\\komorebi-omarchy\\Bar-Backend.ps1';
const WINKEY_GUARD = '{{USER_HOME_ESCAPED}}\\.config\\komorebi-omarchy\\Komorebi-WinKeyGuard.exe';
const POWERSHELL = 'powershell.exe';
const $ = id => document.getElementById(id);

const ICONS = {
  volume: ['\u{F0581}', '\u{F057F}', '\u{F0580}', '\u{F057E}'],
  mute: '\u{F075F}',
  power: '\u{F011}',
  battery: ['\u{F007A}', '\u{F007B}', '\u{F007C}', '\u{F007D}', '\u{F007E}', '\u{F007F}', '\u{F0080}', '\u{F0081}', '\u{F0082}', '\u{F0079}'],
  batteryCharging: ['\u{F089C}', '\u{F0086}', '\u{F0087}', '\u{F0088}', '\u{F089D}', '\u{F0089}', '\u{F089E}', '\u{F008A}', '\u{F008B}', '\u{F0085}'],
  batteryFull: '\u{F0085}',
};

function setText(el, text) {
  if (el.textContent !== text) el.textContent = text;
}

async function backend(...args) {
  const result = await zebar.shellExec(POWERSHELL, [
    '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', BACKEND, ...args,
  ]);
  if (!result || !result.success) {
    throw new Error((result && (result.stderr || result.stdout)) || 'bar backend failed');
  }
  const output = (result.stdout || '').trim();
  return output ? JSON.parse(output) : null;
}

async function action(...args) {
  try { await backend(...args); }
  catch (err) { console.error('Topbar action failed:', err); }
}

// Click actions run in the already compiled, tiny WinKeyGuard executable in
// one-shot argument mode. This avoids starting Windows PowerShell (~0.5 s) for
// every workspace/window/language click; the command exits when it is done.
async function guardExec(...args) {
  const result = await zebar.shellExec(WINKEY_GUARD, args.map(String));
  if (!result || !result.success) {
    throw new Error((result && (result.stderr || result.stdout)) || 'WinKeyGuard action failed');
  }
  return String((result && result.stdout) || '').trim();
}

// Serialize quick focus clicks so two fast presses cannot race each other;
// the second command runs immediately after the first (~0.1 s) one finishes.
let guardActionQueue = Promise.resolve();
function guardAction(...args) {
  guardActionQueue = guardActionQueue.then(async () => {
    try { await guardExec(...args); }
    catch (err) { console.error('Topbar action failed:', err); }
    // Do not restart eagerly here. Closing a healthy subscription opens a gap
    // in which Komorebi can drop zebar.sock as stale. Just verify that the
    // provider reports the state change caused by this action.
    armWorkspaceHealthCheck(WORKSPACE_HEALTH_GRACE_MS + 50);
  });
}

// ----- Native providers ------------------------------------------------------
const providers = zebar.createProviderGroup({
  audio: { type: 'audio' },
  systray: { type: 'systray' },
});

async function openPanel(name) {
  try {
    await zebar.startWidgetPreset(name, 'default', { packId: 'komorebi-omarchy' });
  } catch (err) {
    console.error('Could not open topbar panel:', err);
  }
}

function renderAudio(audio) {
  const button = $('audio');
  const dev = audio && audio.defaultPlaybackDevice;
  const glyph = button.querySelector('.glyph');
  if (!dev) {
    setText(glyph, ICONS.volume[0]);
    button.classList.add('off');
    button.title = 'Звук: устройство вывода не найдено';
    return;
  }
  const volume = Math.round(dev.volume || 0);
  const muted = !!dev.isMuted || volume === 0;
  setText(glyph, muted ? ICONS.mute : ICONS.volume[volume < 34 ? 1 : volume < 67 ? 2 : 3]);
  button.classList.toggle('off', muted);
  button.title = `${dev.name}: ${dev.isMuted ? 'выключен звук' : volume + '%'}\nКлик — панель звука · ПКМ — выключить/включить · колесо — громкость`;
}

function renderKeyboard(keyboard) {
  const button = $('language');
  let raw = String((keyboard && keyboard.layout) || '').replace(/\0/g, '').trim();
  if (!raw) {
    setText(button, '\u2014');
    button.title = 'Раскладка клавиатуры недоступна';
    return;
  }
  const code = raw.split(/[-_]/)[0].toUpperCase();
  setText(button, code);
  button.title = `Раскладка: ${raw}\nКлик — переключить язык`;
}

// ----- Input language (event-driven) ----------------------------------------
// The native keyboard provider polls once per second. WinKeyGuard already owns
// a low-level keyboard hook, so it is spawned here as one process that serves
// both purposes: suppressing a lone Win tap and publishing the foreground
// layout on stdout only when input, focus or our switch script changes it.
let languageWatcher = null;
let languageFallback = null;
let languageRestartTimer = null;
let languageWatcherFailures = 0;
let languageBuffer = '';

function stopLanguageFallback() {
  const fallback = languageFallback;
  languageFallback = null;
  if (fallback) {
    try { Promise.resolve(fallback.stop()).catch(() => { }); } catch (err) { }
  }
}

function startLanguageFallback() {
  if (languageFallback) return;
  languageFallback = zebar.createProvider({ type: 'keyboard', refreshInterval: 1000 });
  languageFallback.onOutput(output => renderKeyboard(output));
  languageFallback.onError(() => { });
}

function scheduleLanguageWatcherRestart() {
  if (languageRestartTimer !== null) return;
  const delays = [500, 1000, 5000, 15000, 60000];
  const delay = delays[Math.min(languageWatcherFailures, delays.length - 1)];
  languageRestartTimer = setTimeout(() => {
    languageRestartTimer = null;
    startLanguageWatcher();
  }, delay);
}

async function startLanguageWatcher() {
  if (languageWatcher) return;
  let child = null;
  try {
    child = await zebar.shellSpawn(WINKEY_GUARD, []);
    languageWatcher = child;
    languageBuffer = '';
    child.onStdout(chunk => {
      languageBuffer += String(chunk);
      let newline;
      while ((newline = languageBuffer.indexOf('\n')) >= 0) {
        const line = languageBuffer.slice(0, newline).trim();
        languageBuffer = languageBuffer.slice(newline + 1);
        if (line.startsWith('LAYOUT ')) {
          const layout = line.slice(7).trim();
          if (!layout) continue;
          languageWatcherFailures = 0;
          stopLanguageFallback();
          renderKeyboard({ layout });
        } else if (line.startsWith('FOCUS ')) {
          if (line.slice(6).trim()) noteWorkspaceForegroundEvent('focus');
        } else if (line === 'RESUME') {
          noteWorkspaceForegroundEvent('resume');
        }
      }
      if (languageBuffer.length > 4096) languageBuffer = '';
    });
    child.onStderr(text => console.error('WinKeyGuard:', String(text).trim()));
    child.onExit(() => {
      if (languageWatcher !== child) return;
      languageWatcher = null;
      languageWatcherFailures += 1;
      if (languageWatcherFailures >= 3) startLanguageFallback();
      scheduleLanguageWatcherRestart();
    });
    // Handshake: stdout may already be buffered before the listener above is
    // registered. WinKeyGuard answers with an immediate LAYOUT snapshot.
    try {
      const pending = child.write('refresh\n');
      if (pending && typeof pending.catch === 'function') pending.catch(() => { });
    } catch (err) { }
  } catch (err) {
    if (languageWatcher === child) languageWatcher = null;
    languageWatcherFailures += 1;
    console.error('Could not start WinKeyGuard event stream:', err);
    if (languageWatcherFailures >= 3) startLanguageFallback();
    scheduleLanguageWatcherRestart();
  }
}

startLanguageWatcher();

// ----- Workspaces and running windows (event-driven) -------------------------
// Zebar's built-in komorebi provider keeps a subscription socket to Komorebi.
// It has no refresh interval: the provider blocks until Komorebi pushes a
// changed state. There is no polling timer. Icons are cached by exe (or by the
// real app behind a UWP ApplicationFrameHost window); the snapshot backend is
// called for an uncached app icon, once at startup, and only while the native
// workspace stream is stalled as described at armWorkspaceHealthCheck below.
const WORKSPACE_ICON_CACHE_KEY = 'komorebi-omarchy.window-icons.v1';
const UWP_HOST_EXE = 'applicationframehost.exe';
let workspaceIconRequestInFlight = false;
const pendingWorkspaceIconKeys = new Set();
const requestedWorkspaceIconKeys = new Set();
let lastWorkspaceOutput = null;
let lastWorkspaceSignature = '';
let workspaceRevision = 0;
let lastWorkspaceOutputAt = 0;
let workspaceHealthTimer = null;
let workspaceFallbackActive = false;
let workspaceSnapshotPromise = null;
let workspaceSnapshotRequestedAgain = false;
const WORKSPACE_HEALTH_GRACE_MS = 250;
const windowIconCache = loadWindowIconCache();
const windowIconKeysByHwnd = new Map();

function loadWindowIconCache() {
  const cache = Object.create(null);
  try {
    const raw = localStorage.getItem(WORKSPACE_ICON_CACHE_KEY);
    const saved = raw ? JSON.parse(raw) : null;
    if (saved && typeof saved === 'object') {
      for (const [key, value] of Object.entries(saved)) {
        if (typeof value === 'string' && value.startsWith('data:image/')) cache[key] = value;
      }
      // Earlier versions cached the generic host icon for every UWP window.
      delete cache[UWP_HOST_EXE];
    }
  } catch (err) {
    console.error('Could not load window icon cache:', err);
  }
  return cache;
}

function saveWindowIconCache() {
  try { localStorage.setItem(WORKSPACE_ICON_CACHE_KEY, JSON.stringify(windowIconCache)); }
  catch (err) { console.error('Could not save window icon cache:', err); }
}

function workspaceExeKey(exe) {
  return String(exe || '').trim().toLowerCase();
}

function workspaceFallbackIcon(exe, title) {
  const base = String(exe || '').split(/[\\/]/).pop().replace(/\.exe$/i, '');
  const source = base || String(title || '').trim();
  return source ? source[0].toUpperCase() : '•';
}

function workspaceUwpAlias(win) {
  const hwnd = Number(win.hwnd);
  const alias = Number.isFinite(hwnd) && hwnd > 0 ? windowIconKeysByHwnd.get(hwnd) : null;
  const title = String(win.title || '').replace(/\s+/g, ' ').trim().toLowerCase();
  return alias && alias.title === title ? alias.key : '';
}

function workspaceWindowIcon(win) {
  const exeKey = workspaceExeKey(win.exe);
  const key = exeKey === UWP_HOST_EXE ? workspaceUwpAlias(win) : exeKey;
  if (key && windowIconCache[key]) return windowIconCache[key];
  const nativeIcon = typeof win.iconPath === 'string' ? win.iconPath : '';
  if (key && nativeIcon.startsWith('data:image/')) {
    windowIconCache[key] = nativeIcon;
    saveWindowIconCache();
    return nativeIcon;
  }
  return '';
}

function collectWorkspaceWindows(workspace) {
  const result = [];
  const seen = new Set();
  function add(win) {
    if (!win || typeof win !== 'object') return;
    const hwnd = Number(win.hwnd) > 0 ? Number(win.hwnd) : 0;
    const exe = String(win.exe || '').trim();
    const title = String(win.title || '').replace(/\s+/g, ' ').trim() ||
      exe.replace(/\.exe$/i, '') || 'Окно';
    const key = hwnd ? `h${hwnd}` : win.id != null ? `i${win.id}` : `t${exe}|${title}`;
    if (seen.has(key)) return;
    seen.add(key);
    result.push({
      key,
      hwnd,
      exe,
      title,
      icon: workspaceWindowIcon(win),
      fallback: workspaceFallbackIcon(exe, title),
    });
  }
  for (const container of workspace.tilingContainers || []) {
    for (const win of (container && container.windows) || []) add(win);
  }
  for (const win of workspace.floatingWindows || []) add(win);
  if (workspace.monocleContainer) {
    for (const win of workspace.monocleContainer.windows || []) add(win);
  }
  if (workspace.maximizedWindow) add(workspace.maximizedWindow);
  return result;
}

function buildWorkspaceModel(output) {
  const monitor = output && (output.currentMonitor || output.focusedMonitor ||
    (Array.isArray(output.allMonitors) ? output.allMonitors[0] : null));
  if (!monitor || !Array.isArray(monitor.workspaces)) return null;
  const focusedIndex = Number(monitor.focusedWorkspaceIndex);
  const groups = [];
  for (let index = 0; index < monitor.workspaces.length; index++) {
    const workspace = monitor.workspaces[index];
    if (!workspace) continue;
    const customName = String(workspace.name || '').trim();
    // Scratchpad is a hidden auxiliary workspace, not one of the 1..10 areas.
    if (customName.toLowerCase() === 'scratchpad') continue;
    const name = customName || String(index + 1);
    const windows = collectWorkspaceWindows(workspace);
    groups.push({ key: `${index}:${name}`, index, name, active: index === focusedIndex, windows });
  }
  return groups.length ? groups : null;
}

function workspaceModelSignature(groups) {
  return JSON.stringify(groups.map(group => [
    group.index,
    group.name,
    group.active,
    group.windows.map(win => [win.key, win.title, win.exe, win.icon || `^${win.fallback}`]),
  ]));
}

function requestWorkspaceIcons(groups) {
  const missing = new Set();
  for (const group of groups) {
    for (const win of group.windows) {
      const key = workspaceExeKey(win.exe);
      const requestKey = key === UWP_HOST_EXE && win.hwnd > 0
        ? `uwp:${win.hwnd}:${win.title.toLowerCase()}`
        : key;
      if (!requestKey || win.icon || requestedWorkspaceIconKeys.has(requestKey)) continue;
      requestedWorkspaceIconKeys.add(requestKey);
      pendingWorkspaceIconKeys.add(requestKey);
      missing.add(requestKey);
    }
  }
  if (missing.size && !workspaceIconRequestInFlight) void refreshWorkspaceIcons();
}

async function refreshWorkspaceIcons() {
  if (workspaceIconRequestInFlight) return;
  workspaceIconRequestInFlight = true;
  pendingWorkspaceIconKeys.clear();
  let changed = false;
  try {
    // One-time lookup per newly seen exe. The backend reads Komorebi state once
    // and extracts associated icons; it is not scheduled or called while idle.
    const snapshot = await backend('-Action', 'snapshot');
    for (const win of (snapshot && snapshot.windows) || []) {
      const hwnd = Number(win.hwnd) > 0 ? Number(win.hwnd) : 0;
      const exeKey = workspaceExeKey(win.exe);
      const key = String(win.iconKey || exeKey).trim().toLowerCase();
      const title = String(win.title || '').replace(/\s+/g, ' ').trim().toLowerCase();
      const alias = hwnd ? windowIconKeysByHwnd.get(hwnd) : null;
      if (exeKey === UWP_HOST_EXE && hwnd && key && key !== exeKey &&
          (!alias || alias.key !== key || alias.title !== title)) {
        windowIconKeysByHwnd.set(hwnd, { key, title });
        changed = true;
      }
      const icon = typeof win.icon === 'string' && win.icon.startsWith('data:image/') ? win.icon : '';
      if (key && icon && windowIconCache[key] !== icon) {
        windowIconCache[key] = icon;
        changed = true;
      }
    }
    if (changed) saveWindowIconCache();
  } catch (err) {
    console.error('Could not read window icons:', err);
  } finally {
    workspaceIconRequestInFlight = false;
    if (changed && lastWorkspaceOutput) {
      lastWorkspaceSignature = '';
      renderWorkspaces(lastWorkspaceOutput);
    }
    // A new exe may have appeared while the snapshot was in flight. Coalesce
    // those requests into another pass, still without any timer.
    if (pendingWorkspaceIconKeys.size) void refreshWorkspaceIcons();
  }
}

function renderWorkspaces(output) {
  const box = $('workspaces');
  const groups = buildWorkspaceModel(output);
  if (!groups) {
    box.hidden = true;
    lastWorkspaceSignature = '';
    return;
  }
  requestWorkspaceIcons(groups);
  const signature = workspaceModelSignature(groups);
  if (signature === lastWorkspaceSignature) return;
  lastWorkspaceSignature = signature;
  box.hidden = false;

  const existingGroups = new Map();
  for (const el of box.children) existingGroups.set(el.dataset.key, el);
  let previousGroup = null;

  for (const group of groups) {
    let el = existingGroups.get(group.key);
    if (el) {
      existingGroups.delete(group.key);
    } else {
      el = document.createElement('div');
      el.dataset.key = group.key;
      el.className = 'workspace-group';
      const badge = document.createElement('button');
      badge.type = 'button';
      badge.className = 'workspace-badge';
      const apps = document.createElement('div');
      apps.className = 'workspace-apps';
      el.append(badge, apps);
    }
    el.className = 'workspace-group' +
      (group.active ? ' active' : '') +
      (group.windows.length ? ' occupied' : '');

    const badge = el.querySelector('.workspace-badge');
    setText(badge, group.name);
    const windowSummary = group.windows.length
      ? group.windows.map(win => win.title).join('\n')
      : 'Нет окон';
    badge.title = `Рабочая область ${group.name}${group.active ? ' · активная' : ''}\n${windowSummary}\nКлик — перейти`;
    badge.setAttribute('aria-label', `Рабочая область ${group.name}: ${windowSummary}`);
    badge.onclick = () => guardAction('focus-workspace', String(group.index));

    const apps = el.querySelector('.workspace-apps');
    const existingWindows = new Map();
    for (const child of apps.children) existingWindows.set(child.dataset.key, child);
    let previousWindow = null;
    for (const win of group.windows) {
      let button = existingWindows.get(win.key);
      if (button) {
        existingWindows.delete(win.key);
      } else {
        button = document.createElement('button');
        button.type = 'button';
        button.className = 'win';
        button.dataset.key = win.key;
        const img = document.createElement('img');
        img.className = 'icon';
        img.alt = '';
        img.draggable = false;
        const fallback = document.createElement('span');
        fallback.className = 'fallback-icon';
        fallback.setAttribute('aria-hidden', 'true');
        button.append(img, fallback);
      }
      const img = button.querySelector('.icon');
      const fallback = button.querySelector('.fallback-icon');
      if (win.icon) {
        if (img.getAttribute('src') !== win.icon) img.src = win.icon;
        img.hidden = false;
        fallback.hidden = true;
      } else {
        img.hidden = true;
        img.removeAttribute('src');
        fallback.hidden = false;
        setText(fallback, win.fallback);
      }
      button.title = win.exe ? `${win.title}\n${win.exe}\nКлик — перейти к окну` : `${win.title}\nКлик — перейти к окну`;
      button.setAttribute('aria-label', win.title);
      button.onclick = () => {
        if (win.hwnd > 0) guardAction('focus-window', String(win.hwnd), String(group.index));
      };
      const wanted = previousWindow ? previousWindow.nextSibling : apps.firstChild;
      if (wanted !== button) apps.insertBefore(button, wanted);
      previousWindow = button;
    }
    for (const stale of existingWindows.values()) stale.remove();

    const wantedGroup = previousGroup ? previousGroup.nextSibling : box.firstChild;
    if (wantedGroup !== el) box.insertBefore(el, wantedGroup);
    previousGroup = el;
  }
  for (const stale of existingGroups.values()) stale.remove();
}

const workspaceProvider = zebar.createProvider({ type: 'komorebi' });
workspaceProvider.onOutput(output => {
  // Native push is authoritative again if it recovers by itself.
  workspaceFallbackActive = false;
  workspaceRevision += 1;
  lastWorkspaceOutputAt = Date.now();
  lastWorkspaceOutput = output;
  renderWorkspaces(output);
});
workspaceProvider.onError(err => console.error('Native komorebi provider error:', err));

// Fallback reads one read-only snapshot. Calls are coalesced: focus events that
// arrive during a read request one more pass, with at most one PowerShell child.
async function refreshWorkspaceStateFromBackend() {
  if (workspaceSnapshotPromise) {
    workspaceSnapshotRequestedAgain = true;
    return workspaceSnapshotPromise;
  }
  workspaceSnapshotPromise = (async () => {
    try {
      do {
        workspaceSnapshotRequestedAgain = false;
        try {
          const snapshot = await backend('-Action', 'workspace-snapshot');
          if (!snapshot || !snapshot.currentMonitor) continue;
          workspaceRevision += 1;
          lastWorkspaceOutputAt = Date.now();
          lastWorkspaceOutput = snapshot;
          renderWorkspaces(snapshot);
        } catch (err) {
          console.error('Could not read workspace snapshot:', err);
          break;
        }
      } while (workspaceSnapshotRequestedAgain);
    } finally {
      workspaceSnapshotPromise = null;
    }
  })();
  return workspaceSnapshotPromise;
}

// WinKeyGuard sees foreground changes independently of Zebar. After such an
// event (or resume from sleep), the native Komorebi provider should publish a
// new state promptly. If its output revision did not move during the one-shot
// grace window, the native push stream is stale: switch to read-only snapshots
// driven by the same events. Do not close/restart its socket: that caused a race
// where Komorebi dropped the subscription. A later native output ends fallback.
// No periodic timer exists; checks run only after real events or topbar actions.
function armWorkspaceHealthCheck(graceMs) {
  if (workspaceFallbackActive) {
    if (workspaceHealthTimer !== null) {
      clearTimeout(workspaceHealthTimer);
      workspaceHealthTimer = null;
    }
    void refreshWorkspaceStateFromBackend();
    return;
  }
  const revisionAtEvent = workspaceRevision;
  const eventAt = Date.now();
  if (workspaceHealthTimer !== null) clearTimeout(workspaceHealthTimer);
  workspaceHealthTimer = setTimeout(() => {
    workspaceHealthTimer = null;
    if (workspaceRevision !== revisionAtEvent) return;
    // Delivery may arrive before the independent foreground notification.
    // A state emitted around this same event means the provider is healthy.
    if (lastWorkspaceOutputAt >= eventAt - 200) return;
    workspaceFallbackActive = true;
    void refreshWorkspaceStateFromBackend();
  }, graceMs);
}

function noteWorkspaceForegroundEvent(kind) {
  armWorkspaceHealthCheck(kind === 'resume' ? WORKSPACE_HEALTH_GRACE_MS + 100 : WORKSPACE_HEALTH_GRACE_MS);
}

// Also seed the initial snapshot once. This covers a cold Zebar start where
// the native provider has not emitted anything yet; normal push events replace
// it immediately and switch the fallback flag off.
workspaceFallbackActive = true;
void refreshWorkspaceStateFromBackend();

const HIDDEN_TRAY_EXES = new Set(['explorer.exe', 'zebar.exe', 'thide.exe', 'flow.launcher.exe', 'flowlauncher.exe']);
// Windows notification-area icons for volume and battery duplicate the bar's
// own white status indicators. Their shell GUIDs are stable; the tooltip
// checks below are a fallback for other Windows builds and localisations.
const HIDDEN_SYSTEM_TRAY_IDS = new Set([
  '7820ae73-23e3-4229-82c1-e41cb67d5b9c', // volume / speakers
  '7820ae75-23e3-4229-82c1-e41cb67d5b9c', // battery status
]);
const HIDDEN_SYSTEM_TRAY_TOOLTIPS = [
  /^(?:динамики|наушники|колонки|speakers?|headphones?|headset|volume)(?:\s*[:(]|\s*$)/i,
  /^(?:состояние батареи|батарея|battery(?:\s+status)?)(?:\s*[:(]|\s*$)/i,
];

function allTrayIcons(tray) {
  return (tray && Array.isArray(tray.icons)) ? tray.icons : [];
}

function visibleTrayIcons(tray) {
  return allTrayIcons(tray).filter(icon => {
    const exe = String(icon.exe || '').split(/[\\/]/).pop().toLowerCase();
    if (HIDDEN_TRAY_EXES.has(exe)) return false;
    if (HIDDEN_SYSTEM_TRAY_IDS.has(String(icon.id || '').toLowerCase())) return false;
    const tooltip = String(icon.tooltip || '').trim();
    if (/^(?:zebar(?:\s+v?[\d.]+)?|taskbar hide|flow launcher)$/i.test(tooltip)) return false;
    if (HIDDEN_SYSTEM_TRAY_TOOLTIPS.some(pattern => pattern.test(tooltip))) return false;
    // Other system duplicates for Bluetooth devices, network and audio are hidden too.
    return !/(bluetooth|headphone|headset|volume|wi-?fi|network|сеть|громкость)/i.test(tooltip);
  });
}

function renderTray(tray) {
  const box = $('tray');
  const icons = visibleTrayIcons(tray);
  const existing = new Map();
  for (const el of box.children) existing.set(el.dataset.id, el);
  let previous = null;
  for (const icon of icons) {
    const id = String(icon.id);
    let button = existing.get(id);
    if (button) {
      existing.delete(id);
    } else {
      button = document.createElement('button');
      button.type = 'button';
      button.className = 'tray-icon';
      button.dataset.id = id;
      const img = document.createElement('img');
      img.className = 'icon';
      img.alt = '';
      img.draggable = false;
      button.append(img);
    }
    const img = button.querySelector('img');
    if (img.src !== icon.iconUrl) img.src = icon.iconUrl;
    button.title = icon.tooltip || icon.exe || 'Фоновое приложение';
    button.onclick = event => { event.preventDefault(); tray.onLeftClick(icon.id); };
    button.oncontextmenu = event => { event.preventDefault(); tray.onRightClick(icon.id); };
    button.onauxclick = event => {
      if (event.button === 1) { event.preventDefault(); tray.onMiddleClick(icon.id); }
    };
    const wanted = previous ? previous.nextSibling : box.firstChild;
    if (wanted !== button) box.insertBefore(button, wanted);
    previous = button;
  }
  for (const idle of existing.values()) idle.remove();
}

// Windows can start Zebar during login before the taskbar finishes announcing
// its existing tray icons. systray_util's first enumeration then returns an
// empty list until the provider is restarted. Re-subscribe while the tray is
// empty: it broadcasts TaskbarCreated again and apps re-add their icons.
let trayRecoveryAttempts = 0;
let trayRecoveryBusy = false;
let trayRecoveryTimer = null;

function scheduleTrayRecovery(delay) {
  if (trayRecoveryTimer !== null) clearTimeout(trayRecoveryTimer);
  trayRecoveryTimer = setTimeout(recoverTray, delay);
}

async function recoverTray() {
  trayRecoveryTimer = null;
  if (trayRecoveryBusy) return;
  if (allTrayIcons(providers.outputMap.systray).length) {
    trayRecoveryAttempts = 0;
    return;
  }
  trayRecoveryBusy = true;
  trayRecoveryAttempts += 1;
  try {
    await providers.raw.systray.restart();
  } catch (err) {
    console.error('Could not refresh native systray provider:', err);
  } finally {
    trayRecoveryBusy = false;
    // No periodic wakeup when the tray is healthy: re-arm only if it is still empty.
    if (!allTrayIcons(providers.outputMap.systray).length) {
      const delay = trayRecoveryAttempts < 12 ? 4000 : trayRecoveryAttempts < 20 ? 15000 : 60000;
      scheduleTrayRecovery(delay);
    }
  }
}

providers.onOutput(map => {
  renderAudio(map.audio);
  renderTray(map.systray);
  if (allTrayIcons(map.systray).length) {
    trayRecoveryAttempts = 0;
    if (trayRecoveryTimer !== null) {
      clearTimeout(trayRecoveryTimer);
      trayRecoveryTimer = null;
    }
  } else if (trayRecoveryTimer === null && !trayRecoveryBusy) {
    scheduleTrayRecovery(5000);
  }
});
providers.onError(errors => {
  console.error('Topbar provider error:', errors);
});

// The first systray emission normally arrives immediately. Arm a single
// startup check in case the provider stays silent while the tray is empty.
scheduleTrayRecovery(5000);

$('audio').onclick = () => openPanel('audio-panel');
$('audio').oncontextmenu = event => {
  event.preventDefault();
  const audio = providers.outputMap.audio;
  const dev = audio && audio.defaultPlaybackDevice;
  if (dev) audio.setMute(!dev.isMuted);
};
$('audio').onwheel = event => {
  event.preventDefault();
  const audio = providers.outputMap.audio;
  const dev = audio && audio.defaultPlaybackDevice;
  if (!dev) return;
  const volume = Math.max(0, Math.min(100, Math.round(dev.volume) + (event.deltaY < 0 ? 5 : -5)));
  audio.setVolume(volume);
};

$('language').onclick = async () => {
  try { await guardExec('switch-language'); }
  catch (err) {
    console.error('Fast topbar language switch failed:', err);
    await action('-Action', 'switch-language');
  }
};

$('power').querySelector('.glyph').textContent = ICONS.power;
$('power').title = 'Питание: блокировка, сон, выход, перезагрузка, выключение';
$('power').onclick = () => openPanel('power-panel');

// ----- Clock -----------------------------------------------------------------
// Update once at each minute boundary instead of polling a provider every second.
let clockTimer = null;
function renderClock() {
  const now = new Date();
  const pad = value => String(value).padStart(2, '0');
  setText($('clock'), `${pad(now.getHours())}:${pad(now.getMinutes())} | ${pad(now.getDate())}.${pad(now.getMonth() + 1)}`);
  const nextMinute = new Date(now.getFullYear(), now.getMonth(), now.getDate(), now.getHours(), now.getMinutes() + 1, 0, 30);
  clockTimer = setTimeout(renderClock, Math.max(100, nextMinute.getTime() - Date.now()));
}
renderClock();

// ----- Battery ----------------------------------------------------------------
// The native Zebar battery provider can emit an error (or stop emitting) after
// returning from sleep. It has no automatic re-subscription, so an error used
// to hide the indicator until the whole bar was restarted. Keep the last good
// reading on screen while the native provider is restarted with backoff, and
// use the Windows battery API through Bar-Backend.ps1 as a temporary fallback.
const BATTERY_REFRESH_MS = 30000;
const BATTERY_STALE_MS = 75000;
const BATTERY_FALLBACK_INTERVAL_MS = 30000;
const batteryProvider = zebar.createProvider({ type: 'battery', refreshInterval: BATTERY_REFRESH_MS });
let batteryLastValidAt = Date.now();
let batteryErrorAt = 0;
let batteryLastRestartAt = 0;
let batteryRecoveryFailures = 0;
let batteryRestartInFlight = false;
let batteryFallbackInFlight = false;
let batteryNextFallbackAt = 0;
let batteryWatchdogTimer = null;

function nativeBatteryCurrent(now = Date.now()) {
  return batteryLastValidAt > 0 &&
    now - batteryLastValidAt < BATTERY_STALE_MS &&
    batteryErrorAt <= batteryLastValidAt;
}

function nextBatteryCheckDelay() {
  const now = Date.now();
  if (nativeBatteryCurrent(now)) {
    // Native data arrives every 30 s and re-arms this deadline each time.
    return Math.max(250, BATTERY_STALE_MS - (now - batteryLastValidAt) + 250);
  }
  // Only an unhealthy provider uses the short recovery loop.
  return 1000;
}

function scheduleBatteryCheck(delay) {
  if (batteryWatchdogTimer !== null) clearTimeout(batteryWatchdogTimer);
  batteryWatchdogTimer = setTimeout(batteryWatchdogTick, Math.max(100, delay));
}

function rescheduleBatteryCheck() {
  scheduleBatteryCheck(nextBatteryCheckDelay());
}

function batteryWatchdogTick() {
  batteryWatchdogTimer = null;
  const now = Date.now();
  if (nativeBatteryCurrent(now)) {
    scheduleBatteryCheck(nextBatteryCheckDelay());
    return;
  }
  if (!batteryFallbackInFlight && now >= batteryNextFallbackAt) refreshBatteryFallback();
  recoverBatteryProvider();
  scheduleBatteryCheck(nextBatteryCheckDelay());
}

async function refreshBatteryFallback() {
  if (batteryFallbackInFlight) return;
  batteryFallbackInFlight = true;
  try {
    const info = await backend('-Action', 'battery-status');
    if (!info || !info.ok) {
      batteryNextFallbackAt = Date.now() + 10000;
      return;
    }
    // Native provider may have recovered while Windows PowerShell was starting.
    if (nativeBatteryCurrent()) return;
    if (renderBattery(info)) {
      batteryNextFallbackAt = Date.now() + BATTERY_FALLBACK_INTERVAL_MS;
    } else {
      batteryNextFallbackAt = Date.now() + 10000;
    }
  } catch (err) {
    batteryNextFallbackAt = Date.now() + 10000;
    console.error('Battery fallback failed:', err);
  } finally {
    batteryFallbackInFlight = false;
    rescheduleBatteryCheck();
  }
}

async function recoverBatteryProvider() {
  if (batteryRestartInFlight) return;
  const now = Date.now();
  const cooldown = batteryRecoveryFailures === 0
    ? 0
    : Math.min(60000, 5000 * Math.pow(2, batteryRecoveryFailures - 1));
  const since = now - Math.max(batteryLastRestartAt, batteryErrorAt, batteryLastValidAt);
  if (since < cooldown) return;
  batteryRestartInFlight = true;
  batteryLastRestartAt = now;
  try {
    await batteryProvider.restart();
    batteryRecoveryFailures += 1;
  } catch (err) {
    batteryRecoveryFailures += 1;
    console.error('Could not restart native battery provider:', err);
  } finally {
    batteryRestartInFlight = false;
    rescheduleBatteryCheck();
  }
}

function formatBatteryTime(milliseconds) {
  if (!Number.isFinite(milliseconds) || milliseconds <= 0) return '';
  const minutes = Math.round(milliseconds / 60000);
  if (minutes < 1) return '<1 мин';
  const hours = Math.floor(minutes / 60);
  const rest = minutes % 60;
  return hours ? `${hours} ч ${rest} мин` : `${rest} мин`;
}

function renderBattery(output) {
  const el = $('battery');
  const raw = output && output.chargePercent;
  const charge = raw === null || raw === undefined || raw === '' ? NaN : Number(raw);
  if (!Number.isFinite(charge)) {
    el.hidden = true;
    return false;
  }
  const percent = Math.max(0, Math.min(100, charge));
  const rounded = Math.round(percent);
  const state = String((output && output.state) || '').toLowerCase();
  const charging = !!output.isCharging || state === 'charging';
  const full = state === 'full';
  const index = Math.min(9, Math.floor(percent / 10));
  $('batteryGlyph').textContent = full
    ? ICONS.batteryFull
    : (charging ? ICONS.batteryCharging[index] : ICONS.battery[index]);
  $('batteryLabel').textContent = `${rounded}%`;
  el.hidden = false;
  el.classList.toggle('charging', charging);
  el.classList.toggle('low', percent <= 15 && !charging);

  const lines = [`Батарея: ${rounded}%`];
  if (charging) lines.push('Заряжается');
  else if (full) lines.push('Заряжена');
  else if (state === 'discharging') lines.push('От батареи');
  const health = Number(output.healthPercent);
  if (Number.isFinite(health) && health > 0) lines.push(`Здоровье: ${Math.round(health)}%`);
  if (charging) {
    const untilFull = formatBatteryTime(Number(output.timeTillFull));
    if (untilFull) lines.push(`До полного заряда: ${untilFull}`);
  } else if (state === 'discharging') {
    const remaining = formatBatteryTime(Number(output.timeTillEmpty));
    if (remaining) lines.push(`Осталось: ${remaining}`);
  }
  const watts = Math.abs(Number(output.powerConsumption));
  if (Number.isFinite(watts) && watts > 0.05) lines.push(`Мощность: ${watts.toFixed(1)} Вт`);
  el.title = lines.join('\n');
  return true;
}

batteryProvider.onOutput(output => {
  if (renderBattery(output)) {
    batteryLastValidAt = Date.now();
    batteryErrorAt = 0;
    batteryRecoveryFailures = 0;
  } else {
    batteryErrorAt = Date.now();
  }
  rescheduleBatteryCheck();
});

batteryProvider.onError(err => {
  batteryErrorAt = Date.now();
  batteryNextFallbackAt = 0;
  $('battery').hidden = true;
  console.error('Native battery provider error:', err);
  rescheduleBatteryCheck();
});

// One deadline is armed while healthy. It is pushed forward by every native
// reading and only turns into a short recovery loop after an error or stall.
scheduleBatteryCheck(nextBatteryCheckDelay());
