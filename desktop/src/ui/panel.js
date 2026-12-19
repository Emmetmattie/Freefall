'use strict';
const $ = id => document.getElementById(id), F = window.freefall;
let s = {}, loud = 0, tap = null, ctx = null, mic = null, playing = [], at = 0, current = null;

function show(n) {
  s = n;
  const on = s.live === 'on';
  $('status').textContent = s.approval ? 'Needs your OK' : s.phase === 'thinking' ? 'Thinking' : s.phase === 'acting' ? 'Working' : s.live === 'connecting' ? 'Connecting…' : on ? (s.speaking ? 'Hearing you' : 'Listening') : 'Ready';
  document.body.dataset.mood = s.error ? 'sad' : s.approval ? 'ask' : s.phase !== 'idle' ? 'busy' : on ? 'listen' : 'calm';
  $('cost').textContent = s.cost > 0 ? '~$' + s.cost.toFixed(3) : '';
  $('needkey').hidden = s.hasKey;
  $('approval').hidden = !s.approval; $('question').textContent = s.approval || '';
  $('error').hidden = !s.error; $('error').textContent = s.error || '';
  const t = on ? [s.heard && '“' + s.heard + '”', s.saying].filter(Boolean).join('\n') : s.said;
  $('text').hidden = !t || !!s.error; $('text').textContent = t || '';
  $('stop').hidden = s.phase === 'idle' && s.live === 'off';
  $('talk').classList.toggle('on', s.live !== 'off');
  $('draft').placeholder = s.live === 'off' ? 'What should I do?' : 'Just talk, or type here';
  if (s.listen && !mic) startMic(); else if (!s.listen && mic) stopMic();
  fit();
}
const fit = () => requestAnimationFrame(() => F.tell('size', $('box').offsetHeight));

async function startMic() {
  const me = mic = {};
  try {
    const stream = await navigator.mediaDevices.getUserMedia({ audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true, channelCount: 1 } });
    if (mic !== me) { stream.getTracks().forEach(t => t.stop()); return; }
    me.stream = stream; ctx ??= new AudioContext({ sampleRate: 24000 }); await ctx.resume();
    if (!ctx.ready) { await ctx.audioWorklet.addModule('worklet.js'); ctx.ready = true; }
    if (mic !== me) { stream.getTracks().forEach(t => t.stop()); return; }
    me.src = ctx.createMediaStreamSource(stream); me.node = new AudioWorkletNode(ctx, 'mic', { numberOfOutputs: 0 });
    me.node.port.onmessage = e => { if (s.live !== 'off') { const a = new Int16Array(e.data); let q = 0; for (const v of a) q += v * v; loud = Math.sqrt(q / a.length) / 32768; } F.tell('mic', new Uint8Array(e.data)); };
    stream.getTracks()[0].onended = () => { if (mic === me) { stopMic(); setTimeout(() => F.ask('state').then(show), 1000); } };   // unplugged, or the computer slept
    me.src.connect(me.node);
  } catch (e) { if (mic === me) { stopMic(); F.tell('micFailed', e.message); } }
}
function stopMic() { const m = mic; mic = null; m?.src?.disconnect(); if (m?.node) m.node.port.onmessage = null; m?.stream?.getTracks().forEach(t => t.stop()); }

F.on('play', (item, bytes) => {
  ctx ??= new AudioContext({ sampleRate: 24000 });
  const i16 = new Int16Array(bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + (bytes.byteLength & ~1))); if (!i16.length) return;
  const b = ctx.createBuffer(1, i16.length, 24000), d = b.getChannelData(0); for (let i = 0; i < i16.length; i++) d[i] = i16[i] / 32768;
  const n = ctx.createBufferSource(); n.buffer = b; n.connect(speaker());
  at = Math.max(at, ctx.currentTime + 0.05);
  if (current?.item !== item) current = { item, start: at };
  n.start(at); at += b.duration; playing.push(n); n.onended = () => playing = playing.filter(x => x !== n);
});
F.on('cut', () => {
  if (!playing.length) return;
  for (const n of playing) { n.onended = null; try { n.stop(); } catch {} } playing = []; at = 0;
  if (current) F.tell('cut', current.item, (ctx.currentTime - current.start) * 1000); current = null;
});
function speaker() { if (!tap) { tap = ctx.createAnalyser(); tap.fftSize = 1024; tap.connect(ctx.destination); } return tap; }
/** Tells the little guy how loud each side is, so his mouth moves. */
setInterval(() => {
  if (s.live === 'off' || !s.live) return;
  let q = 0; if (tap && playing.length) { const d = new Float32Array(1024); tap.getFloatTimeDomainData(d); for (const v of d) q += v * v; }
  F.tell('level', Math.sqrt(q / 1024), loud, playing.length > 0);
}, 60);
/** Two soft rising notes, E5 then B5. */
F.on('chime', () => {
  ctx ??= new AudioContext({ sampleRate: 24000 }); ctx.resume();
  for (const [f, d] of [[659.25, 0], [987.77, 0.09]]) {
    const o = ctx.createOscillator(), v = ctx.createGain(), t = ctx.currentTime + 0.02 + d; o.frequency.value = f; o.connect(v).connect(ctx.destination);
    v.gain.setValueAtTime(0, t); v.gain.linearRampToValueAtTime(0.2, t + 0.008); v.gain.exponentialRampToValueAtTime(0.001, t + 0.5); o.start(t); o.stop(t + 0.5);
  }
});
navigator.mediaDevices.ondevicechange = () => F.tell('micChanged');
F.on('state', show); F.on('focus', () => $('draft').focus());
$('form').onsubmit = e => { e.preventDefault(); const t = $('draft').value.trim(); if (!t) return; $('draft').value = ''; F.tell('send', t); };
$('yes').onclick = () => F.tell('answer', true); $('no').onclick = () => F.tell('answer', false);
for (const [id, what] of [['talk', 'talk'], ['stop', 'stop'], ['gear', 'settings'], ['needkey', 'settings'], ['hide', 'hide'], ['fresh', 'fresh']]) $(id).onclick = () => F.tell(what);
F.ask('state').then(show);
