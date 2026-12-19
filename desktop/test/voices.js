'use strict';
// How often "Jarvis" is caught, and how often something else is taken for it, over many synthetic voices.
//   node test/voices.js wav      makes the recording the self-test plays into the microphone
//   node test/voices.js tune     compares settings
//   node test/voices.js          checks the shipped settings
const path = require('path'), fs = require('fs'), sherpa = require('sherpa-onnx-node'), { Spotter } = require('../src/spotter');
const DIR = path.join(__dirname, '..', 'wake'), V = path.join(DIR, 'voice'), RATE = 24000;
const tts = new sherpa.OfflineTts({ model: { vits: { model: path.join(V, 'vits-vctk.int8.onnx'), tokens: path.join(V, 'tokens.txt'), lexicon: path.join(V, 'lexicon.txt') }, numThreads: 4, provider: 'cpu', debug: 0 }, maxNumSentences: 1 });
function speak(text, sid, speed = 1) {
  const a = tts.generate({ text, sid, speed }); if (!a?.samples?.length) throw new Error('No speech for: ' + text);
  const n = Math.floor(a.samples.length * RATE / a.sampleRate), o = new Float32Array(n);
  for (let i = 0; i < n; i++) { const t = i * a.sampleRate / RATE, k = Math.floor(t); o[i] = a.samples[k] + ((a.samples[k + 1] || 0) - a.samples[k]) * (t - k); }
  return o;
}
let seed = 7; const rnd = () => (seed = (seed * 1103515245 + 12345) & 0x7fffffff) / 0x7fffffff;
/** The voice in an echoey room with noise `snr` dB below it, and quiet before and after. */
function room(v, snr) {
  const pad = RATE * 0.6, x = new Float32Array(v.length + pad * 2); x.set(v, pad);
  for (const [d, g] of [[700, 0.35], [1600, 0.2], [3100, 0.12]]) for (let i = x.length - 1; i >= d; i--) x[i] += x[i - d] * g;
  let p = 0; for (const s of v) p += s * s; const n = Math.sqrt(p / v.length) / 10 ** (snr / 20); let low = 0;
  let top = 0; for (let i = 0; i < x.length; i++) { low = low * 0.9 + (rnd() * 2 - 1) * 0.44; x[i] += low * n * 1.7; top = Math.max(top, Math.abs(x[i])); }
  const k = 0.5 / top; for (let i = 0; i < x.length; i++) x[i] *= k; return x;
}
if (process.argv[2] === 'wav') {
  const v = speak('Jarvis, open the browser and find the weather please.', 12), x = room(v, 25), b = Buffer.alloc(44 + x.length * 2);
  b.write('RIFF', 0); b.writeUInt32LE(36 + x.length * 2, 4); b.write('WAVEfmt ', 8); b.writeUInt32LE(16, 16); b.writeUInt16LE(1, 20); b.writeUInt16LE(1, 22); b.writeUInt32LE(RATE, 24); b.writeUInt32LE(RATE * 2, 28); b.writeUInt16LE(2, 32); b.writeUInt16LE(16, 34); b.write('data', 36); b.writeUInt32LE(x.length * 2, 40);
  x.forEach((s, i) => b.writeInt16LE(Math.round(s * 32767), 44 + i * 2)); fs.writeFileSync(path.join(__dirname, 'jarvis.wav'), b); console.log('Wrote jarvis.wav,', (x.length / RATE).toFixed(1), 's'); process.exit(0);
}
const YES = ['Jarvis.', 'Jarvis, open the browser.', 'Hey Jarvis, what time is it?'];
const NO = ['The service at the harvest festival was nervous and slow.', 'Travis put the jars of marmalade on the shelf.', 'Java is a programming language, and so is JavaScript.', 'Charles is driving his car to the garden party.', 'Please join us for the final chapter of the story.',
  'I think we should leave before it starts to rain again.', 'She was going to tell you about the new job this evening.', 'The journey takes about an hour if the traffic is light.', 'Elvis has left the building, and so has Mavis.', 'Just give us a minute and the jarring noise will stop.'];
const people = Number(process.argv[3]) || 24, good = [], bad = []; let seconds = 0;
for (let p = 0; p < people; p++) {
  const sid = (p * 37) % 109, speed = 0.85 + (p % 5) * 0.09, snr = [25, 15, 8][p % 3];
  for (const t of YES) good.push({ t, snr, x: room(speak(t, sid, speed), snr) });
  for (let k = 0; k < 5; k++) { const x = room(speak(NO[(p + k * 2) % NO.length], sid, speed), snr); seconds += x.length / RATE; bad.push({ t: NO[(p + k * 2) % NO.length], x }); }
}
console.log('RESULT voices made in', Math.round(process.uptime()), 's');
function run(o) {
  const s = new Spotter(DIR, o), hit = x => { s.reset(); for (let i = 0; i < x.length; i += 2400) if (s.feed(x.slice(i, i + 2400), RATE)) return true; return s.feed(new Float32Array(RATE / 2), RATE); };
  const r = good.map(g => ({ ...g, ok: hit(g.x) })), f = bad.filter(b => hit(b.x)), pc = l => (100 * l.filter(q => q.ok).length / l.length).toFixed(0) + '%';
  return { all: r.filter(q => q.ok).length / r.length, wrong: f.length, text: `caught ${pc(r)} (alone ${pc(r.filter(q => q.t === YES[0]))}, with a request ${pc(r.filter(q => q.t === YES[1]))}, hey ${pc(r.filter(q => q.t === YES[2]))}; quiet ${pc(r.filter(q => q.snr === 25))}, noisy ${pc(r.filter(q => q.snr === 8))}), wrong ${f.length} in ${bad.length} sentences (${(seconds / 60).toFixed(0)} min) ${[...new Set(f.map(b => b.t.slice(0, 22)))].join(' | ')}` };
}
if (process.argv[2] === 'tune') {
  for (const [score, threshold] of [[1.5, 0.25], [1, 0.1], [2, 0.1], [2, 0.25], [3, 0.1], [3, 0.3]]) { const t = Date.now(); console.log(`RESULT score ${score} threshold ${threshold}:`, run({ score, threshold }).text, `${Math.round((Date.now() - t) / 1000)} s`); }
} else { const r = run({}); console.log('RESULT', r.text); if (r.all < 0.85 || r.wrong / bad.length > 0.03) { console.log('FAIL  not good enough'); process.exit(1); } }
