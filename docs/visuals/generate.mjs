// Draws the SVG pictures of the documentation in English and Russian. No dependencies.
//   node docs/visuals/generate.mjs           write the files
//   node docs/visuals/generate.mjs --check   fail if they are out of date
// Measurements come from docs/benchmarks/2026-12-22-lab.json.
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const lab = JSON.parse(readFileSync(join(here, "../benchmarks/2026-12-22-lab.json"), "utf8"));

const C = {
  bg: "#0f1014", card: "#17181d", line: "#2b2d36", text: "#f2f4f8", mute: "#a9afbd", dim: "#8a91a1",
  orange: "#ff9f43", teal: "#2dd4bf", pink: "#f472b6", yellow: "#facc15", green: "#4ade80", blue: "#8ab4ff",
};
const SANS = "-apple-system, 'Segoe UI', Helvetica, Arial, sans-serif";
const MONO = "ui-monospace, SFMono-Regular, Menlo, Consolas, monospace";
const esc = (s) => String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
const n = (v) => Number(v.toFixed(2));
const T = (x, y, s, { size = 16, fill = C.mute, weight = 400, anchor = "start", mono = false } = {}) =>
  `<text x="${n(x)}" y="${n(y)}" font-size="${size}" fill="${fill}" font-weight="${weight}" text-anchor="${anchor}"${mono ? ` font-family="${MONO}"` : ""}>${esc(s)}</text>`;
const R = (x, y, w, h, fill, rx = 0, extra = "") => `<rect x="${n(x)}" y="${n(y)}" width="${n(w)}" height="${n(h)}" rx="${rx}" fill="${fill}" ${extra}/>`;
const P = (d, stroke, w = 2, extra = "") => `<path d="${d}" stroke="${stroke}" stroke-width="${w}" fill="none" ${extra}/>`;
const head = (x, y, color) => `<path d="M${x - 9} ${y - 5}L${x} ${y}L${x - 9} ${y + 5}Z" fill="${color}"/>`;
const arrow = (x1, x2, y, color = C.dim, extra = "") => P(`M${x1} ${y}L${x2 - 7} ${y}`, color, 2, extra) + head(x2, y, color);
const svg = (w, h, title, body, defs = "") =>
  `<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="${h}" viewBox="0 0 ${w} ${h}" role="img" font-family="${SANS}">\n<title>${esc(title)}</title>\n${defs}${R(0, 0, w, h, defs ? "url(#bg)" : C.bg, 18)}\n${body.join("\n")}\n</svg>\n`;
const card = (x, y, w, h, color, title, lines) => [
  R(x, y, w, h, C.card, 12, `stroke="${color}" stroke-width="2"`), R(x + 16, y + 15, 34, 4, color, 2),
  T(x + 16, y + 47, title, { size: 19, weight: 700, fill: C.text }),
  ...lines.map((s, i) => T(x + 16, y + 77 + i * 25, s, { size: 15 })),
].join("\n");

const W = {
  en: {
    banner: ["Your Parrot OS.", "Any screen.", "One form creates the server. A passkey opens the desktop.", "Mac · iPad · RDP · Tor when the direct path is blocked", "Mac and iPad", "HTTPS", "bridge + Tor", "your droplet"],
    flowTitle: "From an empty account to a Parrot OS desktop",
    flow: [["1  Create", ["size, region, edition", "Debian 13 droplet", "SSH host key pinned"]], ["2  Convert", ["Parrot OS and kernel", "Hyprland desktop", "runs on the server"]], ["3  Sign in", ["one-time link", "passkey on the device", "no passwords"]], ["4  Work", ["desktop and sound", "clipboard and files", "shared folders"]], ["5  Add devices", ["iPad by QR code", "RDP for 10 minutes", "revoke at any time"]]],
    flowNote: "Close the app during step 2: the installer continues without it",
    routeTitle: "Two ways to the same desktop",
    route: { app: ["ParrotDeck", ["Mac or iPad", "picks the route"]], direct: "Direct: HTTPS 443 and SSH 22", block: "does not answer, stalls or keeps dropping", tor: ["Bridge", ["WebTunnel", "obfs4", "Snowflake"]], net: ["Tor", ["full circuit from", "the device"]], srv: ["Your server", ["gateway and SSH", "", "onion service", "with client key"]], note: "In Automatic mode the app changes to the lower route by itself" },
    setupTitle: "Where setup time goes", total: "11 min 10 s in total",
    steps: { base: "Prepare Debian, repositories", core: "Convert to Parrot OS", kernel: "Full Parrot kernel", desktop: "Hyprland desktop", small: "RDP, Tor, guest, services", boot: "Reboot and final check" },
    setupNote: "One run in a local arm64 VM, 4 vCPU, 22 December 2026. A droplet and its network give other times.",
    s: (v) => v < 60 ? `${v} s` : `${Math.floor(v / 60)} min ${v % 60} s`,
    memTitle: "Idle memory of the desktop", ours: "ParrotDeck services", mb: "MB",
    memNote: "Proportional memory (PSS), no client connected, same VM. The whole system uses 685 MB.",
  },
  ru: {
    banner: ["Своя Parrot OS.", "Любой экран.", "Сервер создаётся одной формой, стол открывается по passkey.", "Mac · iPad · RDP · Tor, если прямой путь закрыт", "Mac и iPad", "HTTPS", "мост и Tor", "ваш сервер"],
    flowTitle: "От пустого аккаунта до рабочего стола Parrot OS",
    flow: [["1  Создание", ["мощность, регион", "сервер на Debian 13", "ключ SSH известен"]], ["2  Установка", ["Parrot OS и ядро", "стол Hyprland", "идёт на сервере"]], ["3  Вход", ["одноразовая ссылка", "passkey устройства", "без паролей"]], ["4  Работа", ["стол и звук", "буфер и файлы", "общие папки"]], ["5  Устройства", ["iPad по QR-коду", "RDP на 10 минут", "отзыв доступа"]]],
    flowNote: "На шаге 2 приложение можно закрыть: установка продолжится без него",
    routeTitle: "Два пути к одному рабочему столу",
    route: { app: ["ParrotDeck", ["Mac или iPad", "выбирает путь"]], direct: "Напрямую: HTTPS 443 и SSH 22", block: "не отвечает, зависает или рвётся", tor: ["Мост", ["WebTunnel", "obfs4", "Snowflake"]], net: ["Tor", ["полная цепочка", "от устройства"]], srv: ["Ваш сервер", ["шлюз и SSH", "", "onion-сервис", "с ключом клиента"]], note: "В режиме «Автоматически» приложение само переходит на нижний путь" },
    setupTitle: "На что уходит время установки", total: "всего 11 мин 10 с",
    steps: { base: "Debian и репозитории", core: "Переход на Parrot OS", kernel: "Полное ядро Parrot", desktop: "Рабочий стол Hyprland", small: "RDP, Tor, агент, службы", boot: "Перезагрузка и проверка" },
    setupNote: "Один прогон в локальной ВМ arm64, 4 vCPU, 22 декабря 2026. На сервере DigitalOcean время будет другим.",
    s: (v) => v < 60 ? `${v} с` : `${Math.floor(v / 60)} мин ${v % 60} с`,
    memTitle: "Память рабочего стола в простое", ours: "Службы ParrotDeck", mb: "МБ",
    memNote: "Пропорциональная память (PSS), клиент не подключён, та же ВМ. Вся система занимает 685 МБ.",
  },
};

function banner(t) {
  const [a, b2, sub, foot, dev, direct, tor, srv] = t.banner, b = [];
  const defs = `<defs><linearGradient id="bg" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#0b1018"/><stop offset="1" stop-color="#08312f"/></linearGradient><linearGradient id="scr" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#0d5f5a"/><stop offset="1" stop-color="#0b1a24"/></linearGradient></defs>\n`;
  for (let x = 40; x < 1200; x += 40) b.push(P(`M${x} 0V380`, "#ffffff", 1, 'opacity="0.025"'));
  for (let y = 40; y < 380; y += 40) b.push(P(`M0 ${y}H1200`, "#ffffff", 1, 'opacity="0.025"'));
  b.push(R(56, 58, 38, 4, C.teal, 2), T(56, 96, "PARROTDECK", { size: 19, weight: 600 }));
  b.push(T(54, 168, a, { size: 56, weight: 800, fill: C.text }), T(54, 234, b2, { size: 56, weight: 800, fill: C.teal }));
  b.push(T(56, 284, sub, { size: 20 }), T(56, 322, foot, { size: 17, fill: C.dim }));
  // Mac and iPad
  b.push(R(700, 92, 178, 116, "url(#scr)", 10, `stroke="${C.blue}" stroke-width="2"`), R(680, 208, 218, 9, C.blue, 4));
  b.push(R(714, 108, 70, 42, "#0b1018", 4, 'opacity="0.75"'), R(794, 108, 70, 84, "#0b1018", 4, 'opacity="0.55"'), T(722, 134, ">_", { size: 16, fill: C.teal, mono: true, weight: 700 }));
  b.push(R(846, 162, 62, 84, "url(#scr)", 8, `stroke="${C.pink}" stroke-width="2"`), T(794, 280, dev, { size: 16, fill: C.text, anchor: "middle" }));
  // Server
  for (let i = 0; i < 3; i++) b.push(R(1036, 104 + i * 46, 116, 38, C.card, 8, `stroke="${C.teal}" stroke-width="2"`), `<circle cx="1056" cy="${123 + i * 46}" r="4.5" fill="${C.green}"/>`, R(1072, 120 + i * 46, 62, 6, "#3a3d49", 3));
  b.push(T(1094, 280, srv, { size: 16, fill: C.text, anchor: "middle" }));
  b.push(arrow(912, 1030, 132, C.teal), T(970, 121, direct, { size: 14, fill: C.teal, anchor: "middle" }));
  b.push(P("M918 204C950 238 990 238 1023 212", C.orange, 2, 'stroke-dasharray="6 5"'), `<path d="M1031 204L1025 215L1018 207Z" fill="${C.orange}"/>`, T(970, 254, tor, { size: 14, fill: C.orange, anchor: "middle" }));
  return svg(1200, 380, `ParrotDeck. ${a} ${b2}`, b, defs);
}

function workflow(t) {
  const colors = [C.orange, C.pink, C.yellow, C.teal, C.green], b = t.flow.map(([h, l], i) => card(20 + i * 236, 20, 208, 148, colors[i], h, l));
  for (let i = 0; i < 4; i++) b.push(arrow(231 + i * 236, 253 + i * 236, 94));
  b.push(P("M360 172V196", C.pink, 2, 'stroke-dasharray="5 5"'), T(376, 206, t.flowNote, { size: 16, fill: C.pink }));
  return svg(1200, 230, t.flowTitle, b);
}

function route(t) {
  const r = t.route, b = [T(28, 42, t.routeTitle, { size: 22, weight: 700, fill: C.text })];
  b.push(R(28, 72, 180, 236, C.card, 12, `stroke="${C.blue}" stroke-width="2"`), R(44, 87, 34, 4, C.blue, 2), T(44, 122, r.app[0], { size: 19, weight: 700, fill: C.text }), ...r.app[1].map((s, i) => T(44, 152 + i * 25, s, { size: 15 })));
  b.push(R(772, 72, 200, 236, C.card, 12, `stroke="${C.teal}" stroke-width="2"`), R(788, 87, 34, 4, C.teal, 2), T(788, 122, r.srv[0], { size: 19, weight: 700, fill: C.text }), ...r.srv[1].map((s, i) => T(788, 152 + i * 25 + (i > 1 ? 26 : 0), s, { size: 15 })));
  b.push(arrow(212, 768, 124, C.teal), T(490, 111, r.direct, { size: 16, fill: C.teal, weight: 600, anchor: "middle" }), T(490, 148, r.block, { size: 14, fill: C.dim, anchor: "middle" }));
  b.push(R(280, 170, 170, 138, C.card, 12, `stroke="${C.orange}" stroke-width="2"`), T(296, 200, r.tor[0], { size: 18, weight: 700, fill: C.text }), ...r.tor[1].map((s, i) => T(296, 226 + i * 23, s, { size: 15 })));
  b.push(R(526, 170, 170, 138, C.card, 12, `stroke="${C.pink}" stroke-width="2"`), T(542, 200, r.net[0], { size: 18, weight: 700, fill: C.text }), ...r.net[1].map((s, i) => T(542, 226 + i * 23, s, { size: 15 })));
  for (const [a, z] of [[212, 276], [454, 522], [700, 768]]) b.push(arrow(a, z, 239, C.orange, 'stroke-dasharray="6 5"'));
  b.push(T(500, 344, r.note, { size: 15, fill: C.dim, anchor: "middle" }));
  return svg(1000, 366, t.routeTitle, b);
}

function setup(t) {
  const s = lab.setup_steps.seconds, rows = [["base", s.base + s.repo, C.blue], ["core", s.core, C.orange], ["kernel", s.kernel, C.yellow], ["desktop", s.desktop, C.teal], ["small", s.rdp + s.tor + s.guest + s.user + s.services, C.pink], ["boot", s.reboot + s.verify, C.green]];
  const x0 = 270, all = rows.reduce((a, r) => a + r[1], 0), scale = (v) => x0 + v / 720 * 690, b = [];
  if (t.s(all) !== t.total.match(/11 .*? 10 \S+/)[0]) throw new Error(`total is ${t.s(all)}`);
  b.push(T(28, 42, t.setupTitle, { size: 22, weight: 700, fill: C.text }), T(972, 42, t.total, { size: 18, weight: 700, fill: C.teal, anchor: "end" }));
  for (let m = 0; m <= 12; m += 2) b.push(P(`M${scale(m * 60)} 66V312`, C.line, 1), T(scale(m * 60), 334, t.s(m * 60).replace(/ 0 \S+$/, ""), { size: 14, fill: C.dim, anchor: "middle" }));
  let at = 0;
  rows.forEach(([k, v, c], i) => {
    const y = 76 + i * 39, end = scale(at + v), left = end + 110 > 985;
    b.push(T(x0 - 14, y + 20, t.steps[k], { size: 16, fill: C.text, anchor: "end" }), R(scale(at), y + 2, Math.max(3, end - scale(at)), 26, c, 4));
    b.push(T(left ? scale(at) - 10 : end + 10, y + 20, t.s(v), { size: 15, weight: 700, fill: c, anchor: left ? "end" : "start" }));
    at += v;
  });
  b.push(T(500, 364, t.setupNote, { size: 14, fill: C.dim, anchor: "middle" }));
  return svg(1000, 384, t.setupTitle, b);
}

function memory(t) {
  const m = lab.idle_memory.pss_kib, mb = (k) => k / 1024, x0 = 220, scale = (v) => x0 + v / 160 * 690, b = [T(28, 42, t.memTitle, { size: 22, weight: 700, fill: C.text })];
  const rows = [["Hyprland", m.Hyprland, C.blue], ["Tor", m.tor, C.orange], ["Xwayland", m.Xwayland, C.blue], ["waybar", m.waybar, C.blue], ["wayvnc", m.wayvnc, C.blue], [t.ours, m["parrotdeck-gateway"] + m["parrotdeck-helper"] + m["deck-guest"], C.teal]];
  for (let v = 0; v <= 160; v += 40) b.push(P(`M${scale(v)} 64V290`, C.line, 1), T(scale(v), 312, v, { size: 14, fill: C.dim, anchor: "middle" }));
  rows.forEach(([k, v, c], i) => {
    const y = 72 + i * 36;
    b.push(T(x0 - 14, y + 19, k, { size: 16, fill: C.text, anchor: "end" }), R(x0, y + 2, scale(mb(v)) - x0, 24, c, 4), T(scale(mb(v)) + 10, y + 19, `${mb(v).toFixed(0)} ${t.mb}`, { size: 15, weight: 700, fill: c }));
  });
  b.push(T(500, 342, t.memNote, { size: 14, fill: C.dim, anchor: "middle" }));
  return svg(1000, 362, t.memTitle, b);
}

let stale = 0;
for (const [lang, t] of Object.entries(W)) for (const [name, draw] of Object.entries({ banner, workflow, route, setup, memory })) {
  const file = join(here, `${name}${lang === "en" ? "" : `.${lang}`}.svg`), out = draw(t);
  if (process.argv.includes("--check")) { if (!existsSync(file) || readFileSync(file, "utf8") !== out) { console.error("out of date:", file); stale = 1; } } else writeFileSync(file, out);
}
process.exit(stale);
