'use strict';
// The Mac version's face: a black box that springs out of the top edge of the screen.
const F = window.freefall, c = document.getElementById('c'), g = c.getContext('2d'), W = 180, H = 108, TAU = Math.PI * 2;
const still = matchMedia('(prefers-reduced-motion: reduce)');
let s = { mood: 'idle', shown: false, limit: null }, level = { out: 0, mic: 0 }, drop = 0, speed = 0, face = 0, mouth = 0, from = null, running = false, last = 0;
const FACE = {
  idle: {}, hello: { eye: 21, smile: [21, 8] }, listening: { eye: 22, dy: -1, smile: [15, 4] }, talking: { open: true },
  thinking: { eye: 18, dy: -3, look: w => 5 + w, flat: 10 }, working: { eye: 15, dy: 2, look: w => w * 3, flat: 12 },
  happy: { eye: 11, dy: 1, smile: [22, 9] }, confused: { left: 0.6, wavy: true }, asking: { eye: 23, dy: -1, o: true },
};
F.on('buddy', n => { if (n.shown && !s.shown) from = null; s = n; if (!running) { running = true; last = performance.now(); requestAnimationFrame(frame); } });
F.on('level', (out, mic) => level = { out, mic });

function step() {   // one 60th of a second
  if (s.shown) {
    from = null; speed = (speed + (1 - drop) * 0.064) * 0.78; drop += speed;
    if (s.limit !== null && drop > s.limit) { drop = s.limit; speed = 0; }
    if (drop > 0.9 || face > 0) face = Math.min(1, face + 1 / 9);
  } else {
    speed = 0; if (face > 0) { face = Math.max(0, face - 1 / 6); return; }
    from ??= { drop, n: 0 }; from.n++; const p = Math.min(1, from.n / 20); drop = from.drop * (1 - p * p);
  }
  const t = s.mood === 'talking' ? Math.min(1, level.out * 7) : s.mood === 'listening' ? Math.min(1, level.mic * 9) : 0; mouth += (t - mouth) * 0.45;
}
function frame(now) {
  if (still.matches || s.flat) { drop = face = s.shown ? 1 : 0; }
  else for (let n = Math.min(10, Math.floor((now - last) / 16.6)); n > 0; n--) { step(); last += 16.6; if (now - last > 200) last = now; }
  draw(still.matches ? 0 : now / 1000);
  if (!s.shown && drop <= 0.001) { running = false; drop = 0; F.tell('buddyGone'); return; }
  requestAnimationFrame(frame);
}
function draw(t) {
  const r = devicePixelRatio, w = innerWidth, h0 = innerHeight; if (c.width !== Math.round(w * r) || c.height !== Math.round(h0 * r)) { c.width = Math.round(w * r); c.height = Math.round(h0 * r); }
  g.setTransform(r, 0, 0, r, 0, 0); g.clearRect(0, 0, w, h0);
  const cx = w / 2, h = H * Math.max(0, drop) + (s.mood === 'listening' ? mouth * 5 * Math.min(1, drop) : 0), q = Math.min(20, h / 2);
  g.fillStyle = '#000'; g.beginPath(); g.roundRect(cx - W / 2, -40, W, h + 40, [0, 0, q, q]); g.fill();
  if (face < 0.01) return;
  const e = FACE[s.mood] || FACE.idle, shift = -14 + (h - H) * 0.6, look0 = e.look ? e.look(t ? Math.sin(t * 3) : 0) : 0;
  let blink = 1, look = 0;
  if (t) { const b = t % 4.1; if (b < 0.13) blink = Math.max(0.12, Math.abs(b - 0.065) / 0.065); const k = t % 7.3; if (k > 5.6 && k < 6.9) look = Math.sin((k - 5.6) / 1.3 * Math.PI) * (t % 14.6 > 7.3 ? 1 : -1); }
  g.globalAlpha = face; g.fillStyle = g.strokeStyle = '#fff'; g.lineCap = 'round';
  for (const side of [-1, 1]) {
    const far = look * side < 0, eh = Math.max(2.5, (e.eye || 20) * blink * (side < 0 ? e.left || 1 : 1) * (far ? 0.78 : 1));
    g.beginPath(); g.roundRect(cx + side * 24 + look0 + look * 7 - 3.5, 64 + shift + (e.dy || 0) + (far ? 2 : 0) - eh / 2, 7, eh, 3.5); g.fill();
  }
  const mx = cx + (look0 + look * 7) * 0.6, my = 80 + shift; g.beginPath();
  if (e.open) { const oh = 3.5 + 8 * mouth, ow = 10 + 3 * mouth; g.roundRect(mx - ow / 2, my - 1.5, ow, oh, Math.min(ow, oh) / 2); g.fill(); }
  else if (e.o) { g.lineWidth = 2.6; g.arc(mx, my + 1.5, 3.5, 0, TAU); g.stroke(); }
  else if (e.flat) { g.lineWidth = 3.2; g.moveTo(mx - e.flat / 2, my + 2); g.lineTo(mx + e.flat / 2, my + 2); g.stroke(); }
  else if (e.wavy) { g.lineWidth = 3; g.moveTo(mx - 9, my + 2); g.bezierCurveTo(mx - 3, my - 3, mx + 3, my + 7, mx + 9, my + 2); g.stroke(); }
  else { const [sw, d] = e.smile || [17, 5]; g.lineWidth = 3.4; g.moveTo(mx - sw / 2, my); g.quadraticCurveTo(mx, my + d, mx + sw / 2, my); g.stroke(); }
  g.globalAlpha = 1;
}
