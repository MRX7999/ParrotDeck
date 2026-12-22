// Receives sound in its own thread and hands it straight to the player, so drawing the desktop cannot make it stutter.
let ws, port, url;
const join = () => {
  ws = new WebSocket(url);
  ws.binaryType = 'arraybuffer';
  ws.onmessage = e => port.postMessage(e.data, [e.data]);
  ws.onclose = () => setTimeout(join, 3000);
};
onmessage = e => { ({ port, url } = e.data); join(); };
