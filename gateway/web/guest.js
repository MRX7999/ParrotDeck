// Guest additions: common clipboard (text, pictures, files), dropping files on the window, sound and links.
// The Mac and iPad apps do the clipboard part natively; in a plain browser its own permissions apply.

import { t, unit } from './i18n.js';

const $ = id => document.getElementById(id);
const wsURL = p => `wss://${location.host}/guest/${p}`;
export const size = n => n < 1e3 ? `${n} ${unit(0)}` : n < 1e6 ? `${(n / 1e3).toFixed(0)} ${unit(1)}` : n < 1e9 ? `${(n / 1e6).toFixed(1)} ${unit(2)}` : `${(n / 1e9).toFixed(2)} ${unit(3)}`;

export class Guest {
  constructor({ native, tell, route, onText, fallback }) {
    Object.assign(this, { native, tell, route, onText, fallback });
    this.on = false;
    this.batch = 0;
    this.#drop();
    addEventListener('focus', () => this.pull());
  }

  // ---- connection

  start() {
    this.want = true;
    if (this.ws) return;
    const ws = this.ws = new WebSocket(wsURL('events'));
    ws.onopen = () => { this.on = true; this.delay = 1000; this.tell({ type: 'guest', on: true }); this.pull(); };
    ws.onmessage = e => this.#event(JSON.parse(e.data)).catch(x => toast(x.message));
    ws.onclose = () => {
      this.ws = null;
      if (this.on) this.tell({ type: 'guest', on: false });
      this.on = false;
      this.delay = Math.min((this.delay ?? 1000) * 1.7, 20000);
      if (this.want) setTimeout(() => this.want && this.start(), this.delay);
    };
  }
  stop() { this.want = false; this.ws?.close(); this.mute(); }

  async put(path, body, method = 'PUT') {
    const r = await fetch(`/guest/${path}`, { method, body });
    const v = await r.json().catch(() => ({}));
    if (!r.ok) throw new Error(v.error ? t(v.error) : t('Error {0}', r.status));
    return v;
  }

  // ---- clipboard

  sendText(text) {
    if (!text) return;
    if (this.on) this.ws.send(JSON.stringify({ t: 'text', text }));
    else this.fallback(text);
  }
  async sendImage(blob) { await this.put('image', blob); }

  async #event(e) {
    switch (e.t) {
      case 'text':
        this.lastText = e.text;
        this.onText(e.text);
        if (this.native) this.tell({ type: 'clipboard', text: e.text });
        else await this.#offerCopy(() => navigator.clipboard.writeText(e.text), t('Text copied in Parrot'));
        break;
      case 'image': {
        const b = await (await fetch(`/guest/image/${e.id}`)).blob();
        if (this.native) this.tell({ type: 'image', data: await base64(b) });
        else await this.#offerCopy(() => navigator.clipboard.write([new ClipboardItem({ 'image/png': b })]), t('Picture copied in Parrot'));
        break;
      }
      case 'files':
        if (this.native) this.tell({ type: 'files', id: e.id, items: e.items });
        else this.#offerFiles(e, t('Copied in Parrot'));
        break;
      case 'offer': this.#offerFiles(e, t('Parrot is sending')); break;
      case 'open':
        // Only on a click: a page inside Parrot must not be able to open anything here by itself.
        if (/^https?:\/\//.test(e.text)) toast(t('Open this link here: {0}', e.text.length > 90 ? e.text.slice(0, 90) + '…' : e.text), t('Open'), () => this.native ? this.tell({ type: 'open', url: e.text }) : open(e.text, '_blank', 'noopener'), 30);
        break;
    }
  }

  async #offerCopy(write, title) {
    try { await write(); } catch { toast(title, t('Copy here'), () => write().catch(x => toast(x.message)), 8); }
  }

  #offerFiles(e, title) {
    const total = e.items.reduce((s, i) => s + i.size, 0), one = e.items.length === 1;
    toast(`${title}: ${one ? e.items[0].name : t('{0} files', e.items.length)}, ${size(total)}`, t('Save here'), async () => {
      if (this.native) return this.tell({ type: 'save', id: e.id, items: e.items });
      for (let i = 0; i < e.items.length; i++) {
        const a = document.createElement('a');
        a.href = `/guest/file/${e.id}/${i}`;
        a.download = '';
        a.click();
        await new Promise(f => setTimeout(f, 400));
      }
    }, 20);
  }

  // A browser that has already been allowed to read the clipboard sends it when its window gets the focus.
  async pull() {
    if (this.native || !this.on) return;
    try {
      const p = await navigator.permissions.query({ name: 'clipboard-read' });
      if (p.state === 'granted') await this.paste();
    } catch { /* Safari and Firefox have no such permission: the button in the clipboard dialog is used there */ }
  }
  async paste() {
    for (const it of await navigator.clipboard.read()) {
      const img = it.types.includes('image/png') && !it.types.includes('text/plain');
      const b = await it.getType(img ? 'image/png' : 'text/plain').catch(() => null);
      if (!b) continue;
      const key = img ? `image ${b.size}` : await b.text();
      if (key === this.lastText) continue;
      this.lastText = key;
      if (img) await this.sendImage(b); else { this.onText(key); this.sendText(key); }
    }
  }

  // ---- files dropped on the desktop go to Downloads

  #drop() {
    let depth = 0;
    const desk = $('desk'), files = e => this.on && [...e.dataTransfer?.types ?? []].includes('Files');
    const show = v => $('drop').hidden = !v;
    desk.addEventListener('dragenter', e => { if (files(e)) { e.preventDefault(); depth++; show(true); } });
    desk.addEventListener('dragover', e => { if (files(e)) { e.preventDefault(); e.dataTransfer.dropEffect = 'copy'; } });
    desk.addEventListener('dragleave', e => { if (files(e) && --depth <= 0) { depth = 0; show(false); } });
    desk.addEventListener('drop', async e => {
      if (!files(e)) return;
      e.preventDefault();
      depth = 0;
      show(false);
      const l = [...e.dataTransfer.items].filter(i => i.kind === 'file').map(i => [i.webkitGetAsEntry?.(), i.getAsFile()]);
      const dirs = l.filter(([x]) => x?.isDirectory).length, list = l.filter(([x, f]) => f && !x?.isDirectory).map(([, f]) => f);
      if (dirs) toast(t('A whole folder is easier to pass through Shared folders in ParrotDeck'));
      if (list.length) await this.upload(list).catch(x => toast(x.message));
    });
  }

  async upload(list) {
    const total = list.reduce((s, f) => s + f.size, 0);
    let done = 0;
    const bar = toast('', null, null, 0);
    try {
      for (const f of list) {
        await new Promise((ok, no) => { // fetch cannot report upload progress
          const x = new XMLHttpRequest();
          x.open('PUT', `/guest/upload?name=${encodeURIComponent(f.name)}`);
          x.upload.onprogress = e => bar.text(t('Sending to Parrot: {0}, {1}%', f.name, Math.round(100 * (done + e.loaded) / (total || 1))));
          x.onload = () => x.status === 200 ? ok() : no(new Error((() => { try { return t(JSON.parse(x.responseText).error); } catch { return t('Error {0}', x.status); } })()));
          x.onerror = () => no(new Error(t('The connection was lost, the file was not sent')));
          x.send(f);
        });
        done += f.size;
      }
    } finally { bar.close(); }
    toast(t('In Parrot Downloads: {0}', list.length === 1 ? list[0].name : t('{0} files', list.length)));
  }

  // ---- sound

  get playing() { return !!this.sound; }
  async toggleSound() {
    if (this.sound) return this.mute();
    const low = !!this.route.tor, rate = low ? 24000 : 48000, channels = low ? 1 : 2;
    const ctx = new AudioContext({ latencyHint: 'interactive' });
    const s = this.sound = { ctx };
    await ctx.resume();
    await ctx.audioWorklet.addModule('/audio.js');
    const n = new AudioWorkletNode(ctx, 'deck', { numberOfInputs: 0, outputChannelCount: [2], processorOptions: { channels, rate } });
    n.connect(ctx.destination);
    if (this.sound !== s) return ctx.close(); // switched off while it was loading
    const pipe = new MessageChannel();
    n.port.postMessage(pipe.port1, [pipe.port1]);
    s.net = new Worker('/audio-net.js');
    s.net.postMessage({ port: pipe.port2, url: wsURL(`audio${low ? '?low=1' : ''}`) }, [pipe.port2]);
  }
  mute() { const s = this.sound; this.sound = null; s?.net?.terminate(); s?.ctx.close(); }
}

async function base64(blob) {
  return new Promise((ok, no) => { const r = new FileReader(); r.onload = () => ok(r.result.slice(r.result.indexOf(',') + 1)); r.onerror = () => no(r.error); r.readAsDataURL(blob); });
}

export function toast(text, action, fn, seconds = 5) {
  const li = document.createElement('li'), s = document.createElement('span');
  s.textContent = text;
  li.append(s);
  const close = () => li.remove();
  if (action) {
    const b = document.createElement('button');
    b.textContent = action;
    b.className = 'primary';
    b.onclick = () => { close(); fn(); };
    li.append(b);
  }
  if (seconds) {
    const x = document.createElement('button');
    x.textContent = '\u2715';
    x.className = 'quiet';
    x.setAttribute('aria-label', t('Close'));
    x.onclick = close;
    li.append(x);
    setTimeout(close, seconds * 1000);
  }
  $('toasts').append(li);
  while ($('toasts').children.length > 4) $('toasts').firstChild.remove();
  return { close, text: t => s.textContent = t };
}
