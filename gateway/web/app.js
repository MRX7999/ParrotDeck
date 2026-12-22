import RFB from './rfb.js';
import { Guest, toast } from './guest.js';
import { t, lang, translatePage } from './i18n.js';

const $ = id => document.getElementById(id);
const native = window.webkit?.messageHandlers?.deck;
const tell = msg => native?.postMessage(msg);
const route = window.deckRoute ?? {}; // set by the app: { tor, rdp: '127.0.0.1:port' } when traffic goes through Tor
const hashArgs = new URLSearchParams(location.hash.slice(1));
const enrollToken = hashArgs.get('enroll');
const nativeChallenge = hashArgs.get('native');
if (location.hash) history.replaceState(null, '', location.pathname);
translatePage(!!native);

// ---- API

async function api(path, body, method = 'POST') {
  const r = await fetch(path, { method, headers: { 'Content-Type': 'application/json' }, body: method === 'POST' ? JSON.stringify(body ?? {}) : undefined });
  const v = await r.json().catch(() => ({}));
  if (!r.ok) {
    if (r.status === 401 && rfb) start();
    throw new Error(v.error ? t(v.error) : t('Error {0}', r.status));
  }
  return v;
}

const un64 = s => Uint8Array.from(atob(s.replace(/-/g, '+').replace(/_/g, '/')), c => c.charCodeAt(0));
const to64 = b => btoa(String.fromCharCode(...new Uint8Array(b))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');

function credentialJSON(c) {
  const r = c.response, response = { clientDataJSON: to64(r.clientDataJSON) };
  for (const k of ['attestationObject', 'authenticatorData', 'signature', 'userHandle']) if (r[k]) response[k] = to64(r[k]);
  if (r.getTransports) response.transports = r.getTransports();
  return { id: c.id, rawId: to64(c.rawId), type: c.type, authenticatorAttachment: c.authenticatorAttachment, clientExtensionResults: c.getClientExtensionResults(), response };
}

async function enroll(name, token = '') {
  const { id, options } = await api('/api/enroll/begin', { token });
  const pk = options.publicKey;
  pk.challenge = un64(pk.challenge);
  pk.user.id = un64(pk.user.id);
  for (const c of pk.excludeCredentials ?? []) c.id = un64(c.id);
  const cred = await navigator.credentials.create({ publicKey: pk });
  await api(`/api/enroll/finish?id=${id}&name=${encodeURIComponent(name)}`, credentialJSON(cred));
}

async function login() {
  const { id, options } = await api('/api/login/begin');
  const pk = options.publicKey;
  pk.challenge = un64(pk.challenge);
  const cred = await navigator.credentials.get({ publicKey: pk });
  await api(`/api/login/finish?id=${id}`, credentialJSON(cred));
}

const human = e => ({
  NotAllowedError: t('The request was cancelled or has expired. Try again.'),
  InvalidStateError: t('This device already has a key. Sign in with it.'),
}[e.name] ?? e.message);

// ---- sign-in screen

const deviceName = () => {
  const ua = navigator.userAgent;
  if (/iPad/.test(ua) || (/Macintosh/.test(ua) && navigator.maxTouchPoints > 1)) return 'iPad';
  if (/iPhone/.test(ua)) return 'iPhone';
  if (/Macintosh/.test(ua)) return 'Mac';
  return /Windows/.test(ua) ? 'Windows' : 'Passkey';
};

function gate(state) {
  $('desk').hidden = true;
  $('gate').hidden = false;
  $('gate-host').textContent = state.host;
  const go = $('gate-go'), err = $('gate-error');
  let action;
  go.hidden = false;
  err.hidden = true;
  $('gate-name').hidden = !enrollToken;
  if (native) {
    $('gate-text').textContent = route.tor ? t('The connection goes over Tor. Confirm with your fingerprint, face or device passcode.') : t('Passkey sign-in opens in a system window.');
    go.textContent = route.tor ? t('Sign in') : t('Sign in with passkey');
    action = async () => tell({ type: 'login' });
    tell({ type: 'gate' });
  } else if (enrollToken) {
    $('gate-title').textContent = t('Add a passkey');
    $('gate-text').textContent = t('Save the key in Apple Passwords to have it on both Mac and iPad. The link works once.');
    $('key-name').value ||= deviceName();
    go.textContent = t('Create key');
    action = async () => { await enroll($('key-name').value, enrollToken); await entered(); };
  } else if (!state.enrolled) {
    $('gate-text').textContent = t('No key has been added yet. Open the link from the ParrotDeck app on your Mac.');
    go.hidden = true;
    return;
  } else {
    $('gate-text').textContent = t('Confirm with your fingerprint, face or device passcode.');
    go.textContent = t('Sign in with passkey');
    action = async () => { await login(); await entered(); };
  }
  go.onclick = async () => {
    go.disabled = true;
    err.hidden = true;
    try { await action(); } catch (e) { err.textContent = human(e); err.hidden = false; }
    go.disabled = false;
  };
}

async function entered() {
  if (!nativeChallenge) return start();
  const { code } = await api('/api/native/code', { challenge: nativeChallenge });
  $('gate-title').textContent = t('Done');
  $('gate-text').textContent = t('You can return to ParrotDeck.');
  $('gate-go').hidden = $('gate-name').hidden = true;
  location.href = `parrotdeck://auth?code=${code}`;
}

// ---- desktop

let rfb = null, retry = 0, timer = 0;

// Without the guest agent text still travels through the desktop connection itself.
const guest = new Guest({ native, tell, route, onText: v => { $('clip-text').value = v; }, fallback: v => rfb?.clipboardPasteFrom(v) });

async function start() {
  clearTimeout(timer);
  let state;
  try { state = await api('/api/state', null, 'GET'); } catch { state = null; }
  if (!state) return again();
  if (!state.authed || nativeChallenge || enrollToken && !state.enrolled) {
    rfb?.disconnect();
    rfb = null;
    guest.stop();
    return gate(state);
  }
  $('gate').hidden = true;
  $('desk').hidden = false;
  $('b-rdp').hidden = !state.rdp;
  rdpActive = !!state.rdpActive;
  $('rdp-stop').hidden = !rdpActive;
  $('b-sound').hidden = !state.guest;
  if (state.guest) guest.start();
  document.title = `Parrot · ${state.host}`;
  connect();
}

function again() {
  $('wait').hidden = false;
  $('wait-text').textContent = retry > 2 ? t('The desktop is not answering yet, trying again') : t('Connecting to the desktop');
  clearTimeout(timer);
  timer = setTimeout(start, Math.min(1000 * 1.6 ** retry++, 10000));
}

function connect() {
  $('wait').hidden = false;
  $('screen').replaceChildren();
  const r = new RFB($('screen'), `wss://${location.host}/ws`, { shared: true, wsProtocols: ['binary'] });
  rfb = r;
  r.scaleViewport = true;
  r.resizeSession = !rdpActive;
  r.focusOnClick = false;
  r.qualityLevel = route.tor ? 4 : 7;
  r.compressionLevel = route.tor ? 6 : 2;
  r.background = '#070c16';
  r.addEventListener('connect', () => {
    retry = 0;
    $('wait').hidden = true;
    tell({ type: 'connected' });
  });
  r.addEventListener('disconnect', () => {
    if (rfb !== r) return;
    rfb = null;
    held.clear();
    again();
  });
  r.addEventListener('clipboard', e => {
    if (guest.on) return;
    $('clip-text').value = e.detail.text;
    tell({ type: 'clipboard', text: e.detail.text });
  });
}

// ---- keyboard
// Printable characters go as symbols, so any local layout (including Russian) types what you see.
// Everything else goes as physical keys, so Hyprland shortcuts work. Command acts as Super.

const held = new Map(); // physical key -> what was sent
let sticky = false;
const SUPER = 0xffeb;
const symbol = ch => { const c = ch.codePointAt(0); return c < 0x100 ? c : 0x1000000 | c; };
const isMod = c => /^(Shift|Control|Alt|Meta)(Left|Right)$/.test(c);

function send(id, keysym, code, down) {
  if (!rfb) return;
  if (down) held.set(id, [keysym, code]);
  else {
    if (!held.has(id)) return;
    [keysym, code] = held.get(id);
    held.delete(id);
  }
  rfb.sendKey(keysym, code, down);
}

const KEYSYMS = { ShiftLeft: 0xffe1, ShiftRight: 0xffe2, ControlLeft: 0xffe3, ControlRight: 0xffe4, AltLeft: 0xffe9, MetaLeft: SUPER, Enter: 0xff0d, Backspace: 0xff08, Tab: 0xff09, Escape: 0xff1b, Delete: 0xffff, ArrowLeft: 0xff51, ArrowUp: 0xff52, ArrowRight: 0xff53, ArrowDown: 0xff54 };

function releaseAll() {
  for (const id of [...held.keys()]) send(id, 0, null, false);
  setSticky(false);
}

function setSticky(on) {
  sticky = on;
  $('b-super').setAttribute('aria-pressed', on);
}

function combo(...codes) {
  if (!rfb) return;
  for (const c of codes) rfb.sendKey(KEYSYMS[c] ?? 0, c, true);
  for (const c of codes.reverse()) rfb.sendKey(KEYSYMS[c] ?? 0, c, false);
}

function onKey(e) {
  if ($('desk').hidden || document.querySelector('dialog[open]') || e.isComposing || e.keyCode === 229) return;
  if (e.target === $('osk') && !e.code) return; // the on-screen keyboard is handled as text
  e.preventDefault();
  e.stopImmediatePropagation();
  const down = e.type === 'keydown';
  let code = e.code || e.key;
  if (code === 'CapsLock' || code === 'Unidentified') return;
  if (code === 'AltRight') code = 'AltLeft';
  if (code === 'MetaRight') code = 'MetaLeft';
  if (!down) {
    if (code === 'MetaLeft') for (const id of [...held.keys()]) if (!isMod(id)) send(id, 0, null, false);
    return send(code, 0, null, false);
  }
  if (isMod(code)) return send(code, KEYSYMS[code], code, true);
  if (sticky) {
    setSticky(false);
    return combo('MetaLeft', code);
  }
  const plain = [...e.key].length === 1 && !e.ctrlKey && !e.altKey && !e.metaKey && code !== 'Space';
  if (plain) send(code, symbol(e.key), null, true);
  else send(code, KEYSYMS[code] ?? 0, code, true);
  // macOS never reports key-up while Command is held.
  if (e.metaKey) send(code, 0, null, false);
}
addEventListener('keydown', onKey, true);
addEventListener('keyup', onKey, true);
addEventListener('blur', releaseAll);
document.addEventListener('visibilitychange', () => document.hidden ? releaseAll() : !rfb && !$('desk').hidden && (retry = 0, start()));

// On-screen keyboard (iPad without a hardware one)
const osk = $('osk'), SEED = '\u200b\u200b';
const seed = () => { osk.value = SEED; osk.setSelectionRange(2, 2); };
osk.addEventListener('focus', seed);
osk.addEventListener('input', () => {
  const v = osk.value;
  if (v.length < SEED.length) combo('Backspace');
  for (const ch of v.replaceAll('\u200b', '')) {
    if (ch === '\n') combo('Enter');
    else if (sticky) { setSticky(false); combo('MetaLeft', /[a-z]/i.test(ch) ? 'Key' + ch.toUpperCase() : 'Space'); }
    else rfb?.sendKey(ch === ' ' ? 0x20 : symbol(ch));
  }
  seed();
});

// ---- toolbar

const canFull = document.documentElement.requestFullscreen && !native;
$('b-full').hidden = !canFull && !native;
const acts = {
  super: () => setSticky(!sticky),
  apps: () => combo('MetaLeft', 'KeyD'),
  term: () => combo('MetaLeft', 'KeyT'),
  files: () => combo('MetaLeft', 'KeyE'),
  close: () => combo('MetaLeft', 'KeyQ'),
  esc: () => combo('Escape'),
  kbd: () => document.activeElement === osk ? osk.blur() : osk.focus(),
  clip: () => { $('clip-read').hidden = !!native || !guest.on; $('d-clip').showModal(); },
  sound: async () => {
    try { await guest.toggleSound(); } catch (e) { guest.mute(); toast(e.message); }
    $('b-sound').setAttribute('aria-pressed', guest.playing);
  },
  rdp: () => { $('rdp-error').hidden = true; $('d-rdp').showModal(); },
  menu: () => { listKeys(); $('d-menu').showModal(); },
  full: () => native ? tell({ type: 'fullscreen' }) : document.fullscreenElement ? document.exitFullscreen() : document.documentElement.requestFullscreen().then(() => navigator.keyboard?.lock?.()),
  hide: () => { $('bar').hidden = true; $('handle').hidden = false; },
  show: () => { $('bar').hidden = false; $('handle').hidden = true; },
};
for (const b of document.querySelectorAll('[data-act]')) {
  b.addEventListener('pointerdown', e => e.preventDefault()); // keep focus where it is
  b.addEventListener('click', () => { acts[b.dataset.act](); if (b.dataset.act !== 'kbd') b.blur(); });
}
for (const d of document.querySelectorAll('dialog')) d.addEventListener('click', e => e.target === d && d.close());

// ---- dialogs

$('clip-send').onclick = () => { guest.sendText($('clip-text').value); $('d-clip').close(); };
$('clip-read').onclick = async () => { try { await guest.paste(); $('d-clip').close(); } catch (e) { toast(human(e)); } };
$('clip-copy').onclick = async () => { await copy($('clip-text').value); $('d-clip').close(); };
const copy = async t => native ? tell({ type: 'copy', text: t }) : navigator.clipboard.writeText(t);

let grant, rdpActive = false;

// The desktop has one size. While RDP is in use it belongs to the RDP client, so this page only scales it.
function setRdpActive(on) {
  rdpActive = on;
  $('rdp-stop').hidden = !on;
  if (rfb) rfb.resizeSession = !on;
}
setInterval(async () => {
  if (!rdpActive || document.hidden) return;
  const s = await api('/api/state', null, 'GET').catch(() => null);
  if (s?.authed && !s.rdpActive) setRdpActive(false);
}, 20000);

// RDP cannot change the size later, so give the desktop the shape of this device's screen first.
async function fitToDevice() {
  if (!rfb) return;
  const { width: a, height: b } = screen, wide = innerWidth > innerHeight; // iPadOS always reports portrait
  let [w, h] = wide ? [Math.max(a, b), Math.min(a, b)] : [Math.min(a, b), Math.max(a, b)];
  const k = Math.min(1, 1920 / Math.max(w, h)); // software H.264: keep it affordable
  [w, h] = [w, h].map(v => Math.round(v * k / 8) * 8);
  const r = rfb;
  r._resizeSession = true;
  for (let i = 0; i < 20 && (r._fbWidth !== w || r._fbHeight !== h); i++) {
    r._screenSize = () => ({ w, h });
    r._requestRemoteResize();
    delete r._screenSize;
    await new Promise(f => setTimeout(f, 150));
  }
  setRdpActive(true);
}
async function guarded(btn, errBox, fn) {
  btn.disabled = true;
  errBox.hidden = true;
  try { await fn(); } catch (e) { errBox.textContent = human(e); errBox.hidden = false; }
  btn.disabled = false;
}
const rdpFile = g => [`full address:s:${route.rdp ?? `${g.host}:${g.port}`}`, `username:s:${g.user}`, 'prompt for credentials:i:1', 'screen mode id:i:2', 'dynamic resolution:i:0', 'smart sizing:i:1', 'audiomode:i:0', 'redirectclipboard:i:1', 'authentication level:i:2', 'autoreconnection enabled:i:1', ''].join('\r\n');
$('rdp-open').onclick = () => guarded($('rdp-open'), $('rdp-error'), async () => {
  await fitToDevice();
  try { grant = await api('/api/rdp/open'); } catch (e) { setRdpActive(false); throw e; }
  for (const [k, v] of Object.entries({ host: route.rdp ?? `${grant.host}:${grant.port}`, user: grant.user, pass: grant.password, ip: route.tor ? t('this device, over Tor') : grant.ip })) $(`rdp-${k}`).textContent = v;
  $('rdp-out').hidden = false;
});
$('rdp-stop').onclick = () => guarded($('rdp-stop'), $('rdp-error'), async () => { await api('/api/rdp/close'); setRdpActive(false); $('rdp-out').hidden = true; });
$('rdp-copy').onclick = () => copy(grant.password);
$('rdp-file').onclick = () => {
  if (native) return tell({ type: 'rdp', file: rdpFile(grant), password: grant.password, host: grant.host });
  const a = document.createElement('a');
  a.href = URL.createObjectURL(new Blob([rdpFile(grant)], { type: 'application/x-rdp' }));
  a.download = 'Parrot.rdp';
  a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 60000);
};

async function listKeys() {
  const keys = await api('/api/keys', null, 'GET'), passkeys = keys.filter(k => !k.device).length;
  const date = s => new Date(s).toLocaleDateString(lang, { day: 'numeric', month: 'long', year: 'numeric' });
  $('keys').replaceChildren(...keys.map(k => {
    const li = document.createElement('li'), d = document.createElement('div'), s = document.createElement('small'), b = document.createElement('button');
    d.textContent = k.name;
    s.textContent = t(k.device ? 'Device key for signing in over Tor, added {0}' : 'Added {0}', date(k.created));
    d.append(s);
    b.textContent = t('Remove');
    b.disabled = !k.device && passkeys < 2;
    b.onclick = () => guarded(b, $('keys-error'), async () => { if (confirm(t('Remove the key “{0}”?', k.name))) { await api(`/api/keys/${k.id}`, null, 'DELETE'); await listKeys(); } });
    li.append(d, b);
    return li;
  }));
}
$('key-add').hidden = !!native;
$('key-add').onclick = () => guarded($('key-add'), $('keys-error'), async () => { await enroll(deviceName()); await listKeys(); });
$('desk-restart').onclick = () => guarded($('desk-restart'), $('keys-error'), async () => {
  if (!confirm(t('All open programs in Parrot will close. Restart the session?'))) return;
  await api('/api/session/restart');
  $('d-menu').close();
});
$('logout').onclick = async () => { await api('/api/logout').catch(() => {}); $('d-menu').close(); start(); };

// ---- hooks for the Mac app

window.deckNative = {
  // Command shortcuts that WebKit would otherwise swallow.
  superKey(code, shift, ctrl, alt) {
    if (!rfb || document.querySelector('dialog[open]')) return;
    const extra = [shift && 'ShiftLeft', ctrl && 'ControlLeft', alt && 'AltLeft'].filter(m => m && !held.has(m));
    combo(...(held.has('MetaLeft') ? [] : ['MetaLeft']), ...extra, code);
  },
  clipboard(text) { $('clip-text').value = text; guest.sendText(text); },
  async image(data) { await guest.sendImage(await (await fetch(`data:image/png;base64,${data}`)).blob()); },
  toast: text => { toast(text); },
  release: releaseAll,
};

start();
