/** Microphone samples as 24 kHz 16-bit chunks of a tenth of a second. */
class Mic extends AudioWorkletProcessor {
  constructor() { super(); this.b = new Int16Array(2400); this.n = 0; }
  process([input]) {
    const c = input[0]; if (!c) return true;
    for (const v of c) { this.b[this.n++] = Math.max(-1, Math.min(1, v)) * 32767; if (this.n === 2400) { this.port.postMessage(this.b.slice().buffer); this.n = 0; } }
    return true;
  }
}
registerProcessor('mic', Mic);
