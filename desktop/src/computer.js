'use strict';
const { screen, desktopCapturer, shell } = require('electron');
const { split, sleep } = require('./input');
const MAX_WIDTH = 1440;

/** Sees the screen and works the mouse and keyboard. */
class Computer {
  constructor({ input, overlay, panel }) { Object.assign(this, { input, overlay, panel, scale: 1, display: screen.getPrimaryDisplay(), expected: null, moved: 0, escs: [], escWas: false, ownKeys: 0 }); }
  get available() { return !!this.input; }

  /** Work on whichever display the pointer is on when a task starts. */
  chooseDisplay() { this.display = screen.getDisplayNearestPoint(screen.getCursorScreenPoint()); }
  async grab(width) {
    const d = this.display = screen.getAllDisplays().find(x => x.id === this.display.id) || screen.getPrimaryDisplay();
    const px = Math.round(d.bounds.width * d.scaleFactor), w = Math.min(width, px), h = Math.round(w * d.bounds.height / d.bounds.width);
    const all = await desktopCapturer.getSources({ types: ['screen'], thumbnailSize: { width: w, height: h } });
    const s = all.find(x => x.display_id === String(d.id)) || all[0];
    if (!s || s.thumbnail.isEmpty()) throw new Error("I can't see the screen: it may be asleep or locked. Wake it and ask again.");
    return s.thumbnail;
  }
  async screenshot() {
    const left = 250 - (Date.now() - (this.acted || 0)); if (left > 0) await sleep(left);   // only after an action
    this.expected = null; this.moved = 0;
    const img = await this.grab(MAX_WIDTH), { width } = img.getSize();
    this.scale = this.display.bounds.width / width;   // screen points per picture pixel
    return { url: 'data:image/jpeg;base64,' + img.toJPEG(80).toString('base64'), image: img };
  }
  async glance() { if (!this.available) return null; try { return 'data:image/jpeg;base64,' + (await this.grab(1024)).toJPEG(75).toString('base64'); } catch { return null; } }

  /** Picture pixels to screen points, kept on the display. */
  dip(x, y) {
    const b = this.display.bounds, c = (v, lo, hi) => Math.min(Math.max(v, lo), hi);
    return { x: c(b.x + (Number(x) || 0) * this.scale, b.x, b.x + b.width - 1), y: c(b.y + (Number(y) || 0) * this.scale, b.y, b.y + b.height - 1) };
  }
  async move(p) {
    const to = screen.dipToScreenPoint({ x: Math.round(p.x), y: Math.round(p.y) }), at = screen.dipToScreenPoint(screen.getCursorScreenPoint());
    for (let i = 1; i <= 8; i++) { const t = i / 8, e = t * t * (3 - 2 * t); this.input.move(at.x + (to.x - at.x) * e, at.y + (to.y - at.y) * e); await sleep(10); }
    this.expected = p; await sleep(15);
  }
  /** True once the user has moved the pointer away from where Midair left it. */
  takenOver() {
    if (!this.expected) return false;
    const c = screen.getCursorScreenPoint();
    return Math.hypot(c.x - this.expected.x, c.y - this.expected.y) > 25;
  }
  /** Waits until the user leaves the pointer alone for a second. */
  async settle() {
    let last = screen.getCursorScreenPoint(), still = Date.now(); const end = Date.now() + 30_000;
    while (Date.now() - still < 1000 && Date.now() < end) { await sleep(100); const c = screen.getCursorScreenPoint(); if (c.x !== last.x || c.y !== last.y) { last = c; still = Date.now(); } }
  }
  /** Runs `body` with our own window letting clicks through, if `p` is under it. */
  async through(p, body) {
    const w = this.panel(), b = w?.isVisible() ? w.getBounds() : null;
    const under = b && p.x >= b.x && p.x < b.x + b.width && p.y >= b.y && p.y < b.y + b.height;
    if (!under) return body();
    w.setIgnoreMouseEvents(true); await sleep(60);
    try { return await body(); } finally { await sleep(60); w.setIgnoreMouseEvents(false); }
  }
  async holding(keys, body) {
    const down = [];
    try { for (const k of keys) { this.input.key(k, true); down.push(k); } return await body(); } finally { for (const k of down.reverse()) this.input.key(k, false); }
  }
  giveBackKeyboard() { const w = this.panel(); if (w?.isFocused()) { w.hide(); w.showInactive(); return sleep(120); } }

  async perform(a) { try { return await this.act(a); } finally { this.acted = Date.now(); } }
  async act(a) {
    const [mods, keys] = split(a.keys), i = this.input;
    switch (a.type) {
      case 'click': case 'double_click': {
        const p = this.dip(a.x, a.y), b = a.button || 'left';
        await this.move(p);
        await this.through(p, () => this.holding(mods, async () => { for (let n = 0; n < (a.type === 'click' ? 1 : 2); n++) { i.button(b, true); await sleep(20); i.button(b, false); await sleep(40); } }));
        break;
      }
      case 'move': await this.move(this.dip(a.x, a.y)); break;
      case 'drag': {
        const path = (a.path || []).map(p => Array.isArray(p) ? this.dip(p[0], p[1]) : this.dip(p.x, p.y)); if (path.length < 2) break;
        await this.move(path[0]);
        await this.through(path[0], () => this.holding(mods, async () => {
          i.button('left', true); await sleep(40);
          try { for (const p of path.slice(1)) await this.move(p); } finally { await sleep(40); i.button('left', false); }
        }));
        break;
      }
      case 'scroll': {
        const p = this.dip(a.x, a.y); await this.move(p);
        await this.through(p, () => this.holding(mods, async () => { i.scroll(a.scroll_x || 0, a.scroll_y || 0); await sleep(60); })); break;
      }
      case 'keypress':
        await this.giveBackKeyboard(); this.ownKeys = Date.now() + 400;
        await this.holding(mods, async () => { for (const k of keys) { i.key(k, true); await sleep(15); i.key(k, false); await sleep(20); } }); break;
      case 'type': await this.giveBackKeyboard(); await i.type(String(a.text ?? '')); break;
      case 'wait': await sleep(1000); break;
    }
    await sleep(60);
  }
  /** Poll this often. True when the user pressed Esc twice within a second. */
  escTwice() {
    if (!this.input) return false;
    const down = this.input.escDown(), pressed = down && !this.escWas; this.escWas = down;
    if (!pressed || Date.now() < this.ownKeys) return false;
    const now = Date.now(); this.escs = this.escs.filter(t => now - t < 1000).concat(now);
    if (this.escs.length < 2) return false; this.escs = []; return true;
  }
  async openURL(url) {
    let u; try { u = new URL(url); } catch {}
    if (!u || !['http:', 'https:'].includes(u.protocol)) return 'Only http and https addresses can be opened.';
    await shell.openExternal(u.href); return 'Opened. Take a screenshot to see it.';
  }
  /** False when this desktop can't show a see-through layer: it would black out the screen. */
  get canDraw() { return !!this.input?.composited(); }
  draw(shapes) { if (!this.canDraw) return false; const n = v => v == null ? v : Number(v) * this.scale; this.overlay.draw(shapes.map(s => ({ ...s, x: n(s.x), y: n(s.y), x2: n(s.x2), y2: n(s.y2) })), this.display.bounds); return true; }
  showText(text, color, background) {
    let b = this.display.bounds; const small = !this.canDraw;
    if (small) { const w = Math.min(640, b.width), h = Math.min(260, b.height); b = { x: Math.round(b.x + (b.width - w) / 2), y: b.y + b.height - h - 80, width: w, height: h }; }
    this.overlay.text({ text: String(text ?? '').slice(0, 1200), color, background, small }, b);
  }
  clear() { this.overlay.clear(); }
}
module.exports = { Computer };
