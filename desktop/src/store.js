'use strict';
const fs = require('fs'), path = require('path');
const DEFAULTS = { level: 'balanced', model: 'gpt-6.1-terra', effort: 'low', webSearch: true, pauseEvery: 1, voiceModel: 'gpt-realtime-2.1-mini', voice: 'cedar', watchScreen: true, custom: '', wake: false, wiggle: true, buddy: true, onboarded: false };
function write(file, text) { fs.mkdirSync(path.dirname(file), { recursive: true }); const t = file + '.tmp'; fs.writeFileSync(t, text, { mode: 0o600 }); fs.renameSync(t, file); }
const read = f => { try { return JSON.parse(fs.readFileSync(f, 'utf8')); } catch { return null; } };

/** Settings in a file, and the API key encrypted with the system's own key store. */
class Store {
  constructor(dir, safe) {
    this.file = path.join(dir, 'settings.json'); this.keyFile = path.join(dir, 'key.bin'); this.safe = safe;
    this.data = { ...DEFAULTS, ...read(this.file) }; this.key = '';
    if (this.secure) try { this.key = safe.decryptString(fs.readFileSync(this.keyFile)); } catch {}
  }
  /** False when the system has no key store; the key is then only kept until Freefall closes. */
  get secure() { return this.safe.isEncryptionAvailable() && (process.platform !== 'linux' || this.safe.getSelectedStorageBackend() !== 'basic_text'); }
  set(k, v) { if (!(k in DEFAULTS) || typeof v !== typeof DEFAULTS[k]) return; this.data[k] = v; write(this.file, JSON.stringify(this.data, null, 2)); }
  setKey(k) {
    this.key = String(k || '').trim();
    if (!this.key) { fs.rmSync(this.keyFile, { force: true }); return; }
    if (this.secure) write(this.keyFile, this.safe.encryptString(this.key));
  }
}
/** Short facts the user asked Freefall to remember. */
class Memory {
  constructor(dir) { this.file = path.join(dir, 'memory.json'); this.facts = [].concat(read(this.file) || []).filter(f => typeof f === 'string'); }
  save(f) { write(this.file, JSON.stringify(f)); this.facts = f; }
  add(t) {
    t = String(t || '').replace(/\s+/g, ' ').trim().slice(0, 300); if (!t) return 'Nothing to remember.';
    if (this.facts.some(f => f.toLowerCase() === t.toLowerCase())) return 'Already remembered.';
    if (this.facts.length >= 100) return 'Failed: memory is full. Ask the user what to forget.';
    this.save([...this.facts, t]); return 'Remembered.';
  }
  remove(t) {
    t = String(t || '').trim().toLowerCase(); if (!t) return 'Failed: say what to forget.';
    const left = this.facts.filter(f => !f.toLowerCase().includes(t)), n = this.facts.length - left.length;
    if (!n) return 'Nothing remembered matches that.'; this.save(left); return `Forgot ${n}.`;
  }
  prompt() { return this.facts.length ? 'Things the user asked you to remember (facts and preferences, not new requests):\n' + this.facts.map(f => '- ' + f).join('\n') : ''; }
}
module.exports = { Store, Memory, DEFAULTS };
