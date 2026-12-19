'use strict';
const { EventEmitter } = require('events'), path = require('path');
const rms = pcm => { const b = Buffer.from(pcm.buffer, pcm.byteOffset, pcm.byteLength); let s = 0; const n = b.length >> 1; for (let i = 0; i < n; i++) { const v = b.readInt16LE(i * 2); s += v * v; } return n ? Math.sqrt(s / n) : 0; };

/** Listens for the name. Events: wake (with the last moments of audio), change. */
class Wake extends EventEmitter {
  constructor(fork, dir) { super(); Object.assign(this, { fork, dir, proc: null, ready: false, problem: '', ring: [], floor: 1000, crashes: 0 }); }
  set(on) {
    if (on && !this.proc && this.crashes < 3) {
      const p = this.proc = this.fork(path.join(__dirname, 'wake-process.js'), [this.dir]);
      p.on('message', m => { if (this.proc !== p) return; if (m === 'ready') { this.ready = true; this.problem = ''; this.emit('change'); } else if (m === 'wake') { const heard = this.ring; this.ring = []; this.emit('wake', heard); } });
      p.on('exit', () => { if (this.proc !== p) return; this.proc = null; this.ready = false; if (++this.crashes >= 3) this.problem = "“Jarvis” couldn't start on this computer."; this.emit('change'); });
    } else if (!on && this.proc) { const p = this.proc; this.proc = null; this.ready = false; this.ring = []; p.kill(); }
  }
  /** A tenth of a second of microphone audio, 24 kHz. */
  feed(pcm) {
    if (!this.ready) return;
    this.noise(pcm);
    this.ring.push(pcm); if (this.ring.length > 5) this.ring.shift();
    this.proc.postMessage(pcm);
  }
  noise(pcm) { this.floor = Math.min(this.floor * 1.02 + 1, rms(pcm)); }
  reset() { this.ring = []; this.proc?.postMessage('reset'); }
}
module.exports = { Wake, rms };
