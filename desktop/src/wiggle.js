'use strict';
/** Spots a quick side-to-side shake: several direction changes, each a real move, within about a second. */
class Wiggle {
  constructor() { this.lastFire = -Infinity; this.reset(); }
  reset() { this.last = null; this.dir = 0; this.turns = []; }
  feed(x, time, inZone) {
    if (!inZone) { this.reset(); return false; }
    const last = this.last; this.last = x;
    if (last === null) { this.extreme = x; return false; }
    if (x === last) return false;
    const dir = x > last ? 1 : -1;
    if (!this.dir) { this.dir = dir; this.extreme = last; return false; }
    if (dir !== this.dir) { if (Math.abs(last - this.extreme) >= 14) this.turns.push(time); this.dir = dir; this.extreme = last; }
    this.turns = this.turns.filter(t => time - t <= 1000);
    if (this.turns.length < 4 || time - this.lastFire <= 2500) return false;
    this.lastFire = time; this.turns = []; return true;
  }
}
/** Follows the pointer pushing straight up into the little guy. `x` from his middle, `y` from the screen's top. */
class Push {
  constructor(width, height) { Object.assign(this, { w: width, h: height, on: false, last: null }); }
  /** null, a limit from 0 to 1, or 'in' once he's pushed all the way up. */
  feed(x, y, out) {
    const last = this.last; this.last = { x, y };
    if (!out || !last) { this.on = false; return null; }
    const column = Math.abs(x) < this.w / 2 + 6, up = last.y - y;
    if (!this.on && column && up > 0 && Math.abs(x - last.x) < up * 1.2 && last.y > this.h - 6 && y <= this.h + 2) this.on = true;
    if (!this.on) return null;
    if (!column || y > last.y + 4) { this.on = false; return null; }
    if (y <= 3) { this.on = false; return 'in'; }
    return Math.min(1, y / this.h);
  }
}
module.exports = { Wiggle, Push };
