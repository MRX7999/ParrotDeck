// Guest additions: common clipboard (text, pictures, files), dropping files on the window, sound and links.
// The Mac and iPad apps do the clipboard part natively; in a plain browser its own permissions apply.

const $ = id => document.getElementById(id);
const wsURL = p => `wss://${location.host}/guest/${p}`;
export const size = n => n < 1e3 ? `${n} Б` : n < 1e6 ? `${(n / 1e3).toFixed(0)} КБ` : n < 1e9 ? `${(n / 1e6).toFixed(1)} МБ` : `${(n / 1e9).toFixed(2)} ГБ`;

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
    if (!r.ok) throw new Error(v.error || `Ошибка ${r.status}`);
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
        else await this.#offerCopy(() => navigator.clipboard.writeText(e.text), 'В Parrot скопирован текст');
        break;
      case 'image': {
        const b = await (await fetch(`/guest/image/${e.id}`)).blob();
        if (this.native) this.tell({ type: 'image', data: await base64(b) });
        else await this.#offerCopy(() => navigator.clipboard.write([new ClipboardItem({ 'image/png': b })]), 'В Parrot скопирована картинка');
        break;
      }
      case 'files':
        if (this.native) this.tell({ type: 'files', id: e.id, items: e.items });
        else this.#offerFiles(e, 'Скопировано в Parrot');
        break;
      case 'offer': this.#offerFiles(e, 'Parrot передаёт'); break;
      case 'open':
        // Only on a click: a page inside Parrot must not be able to open anything here by itself.
        if (/^https?:\/\//.test(e.text)) toast(`Открыть здесь ссылку ${e.text.length > 90 ? e.text.slice(0, 90) + '…' : e.text}`, 'Открыть', () => this.native ? this.tell({ type: 'open', url: e.text }) : open(e.text, '_blank', 'noopener'), 30);
        break;
    }
  }

  async #offerCopy(write, title) {
    try { await write(); } catch { toast(title, 'Скопировать сюда', () => write().catch(x => toast(x.message)), 8); }
  }

  #offerFiles(e, title) {
    const total = e.items.reduce((s, i) => s + i.size, 0), one = e.items.length === 1;
    toast(`${title}: ${one ? e.items[0].name : `файлов ${e.items.length}`}, ${size(total)}`, 'Сохранить здесь', async () => {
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
      if (dirs) toast('Папку целиком удобнее отдать через «Общие папки» в ParrotDeck');
      if (list.length) await this.upload(list).catch(x => toast(x.message));
    });
  }

  async upload(list) {
    const total = list.reduce((s, f) => s + f.size, 0);
    let done = 0;
    const t = toast('', null, null, 0);
    try {
      for (const f of list) {
        await new Promise((ok, no) => { // fetch cannot report upload progress
          const x = new XMLHttpRequest();
          x.open('PUT', `/guest/upload?name=${encodeURIComponent(f.name)}`);
          x.upload.onprogress = e => t.text(`Передаю в Parrot: ${f.name}, ${Math.round(100 * (done + e.loaded) / (total || 1))}%`);
          x.onload = () => x.status === 200 ? ok() : no(new Error((() => { try { return JSON.parse(x.responseText).error; } catch { return `Ошибка ${x.status}`; } })()));
          x.onerror = () => no(new Error('Связь прервалась, файл не передан'));
          x.send(f);
        });
        done += f.size;
      }
    } finally { t.close(); }
    toast(`В «Загрузках» Parrot: ${list.length === 1 ? list[0].name : `файлов ${list.length}`}`);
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
    x.setAttribute('aria-label', 'Закрыть');
    x.onclick = close;
    li.append(x);
    setTimeout(close, seconds * 1000);
  }
  $('toasts').append(li);
  while ($('toasts').children.length > 4) $('toasts').firstChild.remove();
  return { close, text: t => s.textContent = t };
}
