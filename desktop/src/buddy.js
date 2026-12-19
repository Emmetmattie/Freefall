'use strict';
const { EventEmitter } = require('events'), { screen } = require('electron'), { Wiggle, Push } = require('./wiggle');
const W = 180, H = 108, ROOM = { w: 260, h: 132 };

/** The little guy at the top middle of the monitor. Events: wiggle, pushed. */
class Buddy extends EventEmitter {
  /** `mood` gives [mood, busy]; `enabled` whether to show him; `canSee` whether see-through windows work. */
  constructor({ window, mood, enabled, wiggleOn, quiet, canSee }) {
    super(); Object.assign(this, { window, mood, enabled, wiggleOn, quiet, canSee, shown: false, since: 0, flashing: null, dismissed: false, sent: '', limit: null, w: new Wiggle(), p: new Push(W, H) });
    setInterval(() => this.tick(), 100); this.watch();
  }
  flash(mood, ms) { this.flashing = { mood, until: Date.now() + ms }; this.dismissed = false; this.tick(); }
  tick() {
    if (this.window.isDestroyed()) return;   // quitting
    const now = Date.now(); if (this.flashing && this.flashing.until < now) this.flashing = null;
    let [mood, busy] = this.mood(); if (this.flashing) { mood = this.flashing.mood; busy = true; }
    if (!busy) this.dismissed = false; else if (!this.dismissed) this.quietSince = now;
    const show = this.enabled() && !this.dismissed && now - (this.quietSince ?? -1e9) < 2500;
    if (show && !this.shown) { this.place(screen.getDisplayNearestPoint(screen.getCursorScreenPoint())); this.since = now; }
    this.shown = show; this.send(mood);
  }
  place(d) {
    const b = d.bounds, see = this.canSee(), w = see ? ROOM.w : W, h = see ? ROOM.h : H;
    this.at = { x: b.x + b.width / 2, y: b.y }; this.window.setBounds({ x: Math.round(this.at.x - w / 2), y: b.y, width: w, height: h });
    this.window.showInactive(); this.window.setAlwaysOnTop(true, 'screen-saver');
  }
  send(mood = this.lastMood) { this.lastMood = mood; const m = { mood, shown: this.shown, limit: this.limit, flat: !this.canSee() }, s = JSON.stringify(m); if (s !== this.sent) { this.sent = s; this.window.webContents.send('buddy', m); } }
  gone() { if (!this.shown && !this.window.isDestroyed()) this.window.hide(); }
  /** Follows the pointer, closely only near the top or while he's out. */
  watch() {
    if (this.window.isDestroyed()) return;
    const p = screen.getCursorScreenPoint(), b = screen.getDisplayNearestPoint(p).bounds, y = p.y - b.y;
    if (!this.quiet()) {
      const out = this.shown && this.at && Date.now() - this.since > 700, r = out ? this.p.feed(p.x - this.at.x, p.y - this.at.y, true) : this.p.feed(0, 0, false);
      if (r === 'in') { this.limit = null; this.dismissed = true; this.flashing = null; this.shown = false; this.send(); this.emit('pushed'); }
      else if (r !== this.limit) { this.limit = r; this.send(); }
      if (this.w.feed(p.x, Date.now(), this.wiggleOn() && y <= 12 && Math.abs(p.x - b.x - b.width / 2) <= 200)) this.emit('wiggle');
    } else this.w.reset();
    setTimeout(() => this.watch(), this.shown || y < 100 ? 16 : 80);
  }
}
module.exports = { Buddy, H };
