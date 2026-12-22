// Plays raw 16-bit samples from Parrot. A short buffer hides network jitter; if it grows, old sound is dropped.
class Deck extends AudioWorkletProcessor {
  constructor(o) {
    super();
    ({ channels: this.ch, rate: this.rate } = o.processorOptions);
    this.buf = new Float32Array(this.rate * this.ch * 2);
    this.r = this.w = 0; // frames, ever growing
    this.play = false;
    this.port.onmessage = m => m.data.onmessage = e => {
      const s = new Int16Array(e.data), size = this.buf.length / this.ch;
      for (let i = 0; i < s.length; i++) this.buf[(this.w * this.ch + i) % this.buf.length] = s[i] / 32768;
      this.w += s.length / this.ch;
      if (this.w - this.r > this.rate * 0.5) this.r = this.w - this.rate * 0.15; // never lag more than half a second
      if (this.w - this.r > size) this.r = this.w - size;
    };
  }
  process(_, [out]) {
    if (!this.play && this.w - this.r > this.rate * 0.12) { this.play = true; this.r = Math.floor(this.r); }
    const step = this.rate / sampleRate, size = this.buf.length / this.ch;
    for (let i = 0; i < out[0].length && this.play; i++) {
      if (this.w - this.r < 2) { this.play = false; break; }
      const f = Math.floor(this.r), k = this.r - f;
      for (let c = 0; c < out.length; c++) {
        const ch = Math.min(c, this.ch - 1), at = n => this.buf[(n % size) * this.ch + ch];
        out[c][i] = at(f) * (1 - k) + at(f + 1) * k;
      }
      this.r += step;
    }
    return true;
  }
}
registerProcessor('deck', Deck);
