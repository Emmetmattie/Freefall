'use strict';
const $ = id => document.getElementById(id), F = window.freefall;
let s = {}, ctx = null, mic = null, playing = [], at = 0, current = null;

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
  if (s.live !== 'off' && !mic) startMic(); else if (s.live === 'off' && mic) stopMic();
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
    me.node.port.onmessage = e => F.tell('mic', new Uint8Array(e.data)); me.src.connect(me.node);
  } catch (e) { if (mic === me) { stopMic(); F.tell('micFailed', e.message); } }
}
function stopMic() { const m = mic; mic = null; m?.src?.disconnect(); if (m?.node) m.node.port.onmessage = null; m?.stream?.getTracks().forEach(t => t.stop()); }

F.on('play', (item, bytes) => {
  ctx ??= new AudioContext({ sampleRate: 24000 });
  const i16 = new Int16Array(bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + (bytes.byteLength & ~1))); if (!i16.length) return;
  const b = ctx.createBuffer(1, i16.length, 24000), d = b.getChannelData(0); for (let i = 0; i < i16.length; i++) d[i] = i16[i] / 32768;
  const n = ctx.createBufferSource(); n.buffer = b; n.connect(ctx.destination);
  at = Math.max(at, ctx.currentTime + 0.05);
  if (current?.item !== item) current = { item, start: at };
  n.start(at); at += b.duration; playing.push(n); n.onended = () => playing = playing.filter(x => x !== n);
});
F.on('cut', () => {
  if (!playing.length) return;
  for (const n of playing) { n.onended = null; try { n.stop(); } catch {} } playing = []; at = 0;
  if (current) F.tell('cut', current.item, (ctx.currentTime - current.start) * 1000); current = null;
});
F.on('state', show); F.on('focus', () => $('draft').focus());
$('form').onsubmit = e => { e.preventDefault(); const t = $('draft').value.trim(); if (!t) return; $('draft').value = ''; F.tell('send', t); };
$('yes').onclick = () => F.tell('answer', true); $('no').onclick = () => F.tell('answer', false);
for (const [id, what] of [['talk', 'talk'], ['stop', 'stop'], ['gear', 'settings'], ['needkey', 'settings'], ['hide', 'hide'], ['fresh', 'fresh']]) $(id).onclick = () => F.tell(what);
F.ask('state').then(show);
