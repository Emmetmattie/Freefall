'use strict';
const F = window.freefall, svg = document.getElementById('svg'), card = document.getElementById('card'), NS = 'http://www.w3.org/2000/svg';
const COLORS = { red: '#ff453a', yellow: '#ffd60a', green: '#30d158', blue: '#0a84ff', white: '#ffffff' };
let fade = null;
function el(name, a, c) { const e = document.createElementNS(NS, name); for (const k in a) e.setAttribute(k, a[k]); if (c) { e.setAttribute('stroke', c); e.setAttribute('fill', 'none'); } svg.append(e); return e; }
F.on('draw', shapes => {
  for (const s of shapes) {
    const c = COLORS[s.color] || COLORS.red, x = s.x || 0, y = s.y || 0, x2 = s.x2 ?? x + 60, y2 = s.y2 ?? y + 60;
    const l = Math.min(x, x2), t = Math.min(y, y2), w = Math.abs(x2 - x), h = Math.abs(y2 - y);
    if (s.kind === 'rect') el('rect', { x: l, y: t, width: w, height: h, rx: 6 }, c);
    else if (s.kind === 'text') { const e = el('text', { x: x + 10, y: y + 22, fill: c }); e.textContent = s.text || ''; const b = e.getBBox(), r = el('rect', { x: b.x - 10, y: b.y - 6, width: b.width + 20, height: b.height + 12, rx: 8, class: 'label' }); svg.insertBefore(r, e); }
    else if (s.kind === 'arrow' || s.kind === 'line') {
      let d = `M${x} ${y}L${x2} ${y2}`; const a = Math.atan2(y2 - y, x2 - x);
      if (s.kind === 'arrow') for (const q of [0.5, -0.5]) d += `M${x2} ${y2}L${x2 - 18 * Math.cos(a + q)} ${y2 - 18 * Math.sin(a + q)}`;
      el('path', { d }, c);
    } else el('ellipse', { cx: l + w / 2, cy: t + h / 2, rx: w / 2, ry: h / 2 }, c);
  }
});
F.on('card', c => {
  const ok = v => typeof v === 'string' && CSS.supports('color', v) ? v : '';
  document.body.classList.toggle('small', !!c.small); card.textContent = c.text; card.style.color = ok(c.color); card.style.background = ok(c.background); card.hidden = false;
  clearTimeout(fade); fade = setTimeout(() => { card.hidden = true; if (!svg.childElementCount) F.tell('overlayEmpty'); }, Math.min(60, 6 + c.text.length / 12) * 1000);
});
F.on('clear', () => { clearTimeout(fade); svg.replaceChildren(); card.hidden = true; });
