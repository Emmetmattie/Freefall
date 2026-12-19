'use strict';
// Real mouse and keyboard events. Positions are physical pixels.
const sleep = ms => new Promise(r => setTimeout(r, ms));
// name: [Windows virtual key, X11 keysym]
const KEYS = {
  ENTER: [0x0D, 0xFF0D], RETURN: [0x0D, 0xFF0D], TAB: [0x09, 0xFF09], SPACE: [0x20, 0x20], ' ': [0x20, 0x20], BACKSPACE: [0x08, 0xFF08], DELETE: [0x2E, 0xFFFF], DEL: [0x2E, 0xFFFF],
  INSERT: [0x2D, 0xFF63], ESC: [0x1B, 0xFF1B], ESCAPE: [0x1B, 0xFF1B], LEFT: [0x25, 0xFF51], ARROWLEFT: [0x25, 0xFF51], UP: [0x26, 0xFF52], ARROWUP: [0x26, 0xFF52],
  RIGHT: [0x27, 0xFF53], ARROWRIGHT: [0x27, 0xFF53], DOWN: [0x28, 0xFF54], ARROWDOWN: [0x28, 0xFF54], HOME: [0x24, 0xFF50], END: [0x23, 0xFF57], PAGEUP: [0x21, 0xFF55], PAGEDOWN: [0x22, 0xFF56],
  PRINTSCREEN: [0x2C, 0xFF61], CAPSLOCK: [0x14, 0xFFE5], MENU: [0x5D, 0xFF67],
  CTRL: [0x11, 0xFFE3], CONTROL: [0x11, 0xFFE3], SHIFT: [0x10, 0xFFE1], ALT: [0x12, 0xFFE9], OPTION: [0x12, 0xFFE9],
  META: [0x5B, 0xFFEB], SUPER: [0x5B, 0xFFEB], WIN: [0x5B, 0xFFEB], WINDOWS: [0x5B, 0xFFEB], CMD: [0x5B, 0xFFEB], COMMAND: [0x5B, 0xFFEB],
};
for (let i = 1; i <= 12; i++) KEYS['F' + i] = [0x6F + i, 0xFFBD + i];
const MODS = new Set(['CTRL', 'CONTROL', 'SHIFT', 'ALT', 'OPTION', 'META', 'SUPER', 'WIN', 'WINDOWS', 'CMD', 'COMMAND']);
const norm = k => k === ' ' ? ' ' : String(k).toUpperCase().replace(/[_ ]/g, '');
/** Modifiers first, then the other keys. */
function split(keys) { const k = (keys || []).map(String); return [k.filter(x => MODS.has(norm(x))), k.filter(x => !MODS.has(norm(x)))]; }

function windows() {
  const koffi = require('koffi'), u = koffi.load('user32.dll');
  const SendInput = u.func('uint32 __stdcall SendInput(uint32 n, void *inputs, int size)');
  const SetCursorPos = u.func('bool __stdcall SetCursorPos(int x, int y)');
  const VkKeyScanW = u.func('int16 __stdcall VkKeyScanW(uint16 ch)');
  const MapVirtualKeyW = u.func('uint32 __stdcall MapVirtualKeyW(uint32 code, uint32 type)');
  const GetAsyncKeyState = u.func('int16 __stdcall GetAsyncKeyState(int vk)');
  const SIZE = 40, EXTENDED = new Set([0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x2C, 0x2D, 0x2E, 0x5B, 0x5D]);
  const emit = list => {
    const b = Buffer.alloc(SIZE * list.length);
    list.forEach((i, n) => {
      const o = n * SIZE;
      if (i.mouse) { b.writeUInt32LE(0, o); b.writeInt32LE(i.data || 0, o + 16); b.writeUInt32LE(i.mouse, o + 20); }
      else { b.writeUInt32LE(1, o); b.writeUInt16LE(i.vk || 0, o + 8); b.writeUInt16LE(i.scan || 0, o + 10); b.writeUInt32LE(i.flags || 0, o + 12); }
    });
    if (SendInput(list.length, b, SIZE) !== list.length) throw new Error("Windows blocked that input. Apps running as administrator can't be controlled.");
  };
  const key = (vk, down) => emit([{ vk, scan: MapVirtualKeyW(vk, 0), flags: (EXTENDED.has(vk) ? 1 : 0) | (down ? 0 : 2) }]);
  const BUTTON = { left: [2, 4], right: [8, 16], wheel: [32, 64], back: [128, 256, 1], forward: [128, 256, 2] };
  const unicode = c => emit([{ scan: c, flags: 4 }, { scan: c, flags: 6 }]);
  return {
    move: (x, y) => { SetCursorPos(Math.round(x), Math.round(y)); emit([{ mouse: 1 }]); },
    button: (name, down) => { const b = BUTTON[name] || BUTTON.left; emit([{ mouse: b[down ? 0 : 1], data: b[2] }]); },
    scroll: (dx, dy) => { if (dy) emit([{ mouse: 0x800, data: Math.round(-dy * 1.2) }]); if (dx) emit([{ mouse: 0x1000, data: Math.round(dx * 1.2) }]); },
    key: (name, down) => {
      const k = KEYS[norm(name)]; if (k) return key(k[0], down);
      const v = VkKeyScanW(String(name).toLowerCase().charCodeAt(0));
      if (v === -1) { if (down) unicode(String(name).charCodeAt(0)); return; }
      const shift = (v >> 8) & 1;
      if (shift && down) key(0x10, true); key(v & 255, down); if (shift && !down) key(0x10, false);
    },
    type: async text => {
      for (const line of text.replace(/\r\n?/g, '\n').split(/([\n\t])/)) {
        if (line === '\n' || line === '\t') { const vk = line === '\n' ? 0x0D : 0x09; key(vk, true); key(vk, false); await sleep(8); continue; }
        for (let i = 0; i < line.length; i++) { unicode(line.charCodeAt(i)); if (i % 8 === 7) await sleep(8); }
      }
    },
    composited: () => true,
    escDown: () => (GetAsyncKeyState(0x1B) & 0x8000) !== 0,
  };
}

function x11() {
  const koffi = require('koffi'), X = koffi.load('libX11.so.6'), T = koffi.load('libXtst.so.6');
  const XOpenDisplay = X.func('void *XOpenDisplay(const char *name)'), XFlush = X.func('int XFlush(void *d)'), XSync = X.func('int XSync(void *d, int discard)');
  const XKeysymToKeycode = X.func('uint8 XKeysymToKeycode(void *d, ulong sym)'), XkbKeycodeToKeysym = X.func('ulong XkbKeycodeToKeysym(void *d, uint8 code, uint group, uint level)');
  const XDisplayKeycodes = X.func('int XDisplayKeycodes(void *d, _Out_ int *min, _Out_ int *max)');
  const XChangeKeyboardMapping = X.func('int XChangeKeyboardMapping(void *d, int first, int per, ulong *syms, int count)');
  const XQueryKeymap = X.func('int XQueryKeymap(void *d, _Out_ uint8 *keys)');
  const FakeKey = T.func('int XTestFakeKeyEvent(void *d, uint code, int down, ulong delay)'), FakeButton = T.func('int XTestFakeButtonEvent(void *d, uint b, int down, ulong delay)');
  const FakeMotion = T.func('int XTestFakeMotionEvent(void *d, int screen, int x, int y, ulong delay)');
  const XInternAtom = X.func('ulong XInternAtom(void *d, const char *name, int only)'), XGetSelectionOwner = X.func('ulong XGetSelectionOwner(void *d, ulong sel)'), XDefaultScreen = X.func('int XDefaultScreen(void *d)');
  const d = XOpenDisplay(null); if (!d) throw new Error("Couldn't reach the X11 display.");
  const min = [0], max = [0]; XDisplayKeycodes(d, min, max);
  const n = v => Number(v);
  // A key nobody uses, borrowed to type characters the keyboard layout doesn't have.
  let spare = 0; for (let c = max[0]; c >= min[0] && !spare; c--) if ([0, 1].every(l => n(XkbKeycodeToKeysym(d, c, 0, l)) === 0)) spare = c;
  const raw = (code, down) => { FakeKey(d, code, down ? 1 : 0, 0); XFlush(d); };
  const SHIFT = XKeysymToKeycode(d, 0xFFE1);
  /** The keycode for a keysym, and whether it needs Shift; null if the layout lacks it. */
  const find = sym => { const c = XKeysymToKeycode(d, sym); if (!c) return null; if (n(XkbKeycodeToKeysym(d, c, 0, 0)) === sym) return [c, false]; if (n(XkbKeycodeToKeysym(d, c, 0, 1)) === sym) return [c, true]; return null; };
  const symOf = cp => (cp >= 0x20 && cp < 0x7F) || (cp >= 0xA0 && cp < 0x100) ? cp : 0x01000000 + cp;
  const BUTTON = { left: 1, wheel: 2, right: 3, back: 8, forward: 9 };
  return {
    move: (x, y) => { FakeMotion(d, -1, Math.round(x), Math.round(y), 0); XFlush(d); },
    button: (name, down) => { FakeButton(d, BUTTON[name] || 1, down ? 1 : 0, 0); XFlush(d); },
    scroll: (dx, dy) => {
      for (const [v, back, fwd] of [[dy, 4, 5], [dx, 6, 7]]) for (let i = 0; i < Math.min(50, Math.ceil(Math.abs(v || 0) / 53)); i++) { const b = v < 0 ? back : fwd; FakeButton(d, b, 1, 0); FakeButton(d, b, 0, 0); }
      XFlush(d);
    },
    key: (name, down) => {
      const k = KEYS[norm(name)], f = find(k ? k[1] : symOf(String(name).toLowerCase().codePointAt(0)));
      if (!f) return;
      if (f[1] && down) raw(SHIFT, true); raw(f[0], down); if (f[1] && !down) raw(SHIFT, false);
    },
    type: async text => {
      try {
        for (const ch of text.replace(/\r\n?/g, '\n')) {
          const sym = ch === '\n' ? 0xFF0D : ch === '\t' ? 0xFF09 : symOf(ch.codePointAt(0)), f = find(sym);
          if (f) { if (f[1]) raw(SHIFT, true); raw(f[0], true); raw(f[0], false); if (f[1]) raw(SHIFT, false); await sleep(6); }
          else if (spare) {
            XChangeKeyboardMapping(d, spare, 2, [sym, sym], 1); XSync(d, 0); await sleep(40);
            raw(spare, true); raw(spare, false); await sleep(40);   // apps look the key up when they handle it
          }
        }
      } finally { if (spare) { XChangeKeyboardMapping(d, spare, 2, [0, 0], 1); XSync(d, 0); } }
    },
    /** Whether this desktop can show see-through windows. */
    composited: () => n(XGetSelectionOwner(d, XInternAtom(d, '_NET_WM_CM_S' + XDefaultScreen(d), 0))) !== 0,
    escDown: () => { const k = Buffer.alloc(32), c = XKeysymToKeycode(d, 0xFF1B); XQueryKeymap(d, k); return (k[c >> 3] & (1 << (c & 7))) !== 0; },
  };
}
const wayland = () => process.platform === 'linux' && (process.env.XDG_SESSION_TYPE === 'wayland' || (!!process.env.WAYLAND_DISPLAY && process.env.XDG_SESSION_TYPE !== 'x11'));
/** The backend for this system, or null when it can't be controlled (Wayland doesn't allow it). */
function open() { if (process.platform === 'win32') return windows(); if (process.platform === 'linux' && !wayland()) return x11(); return null; }
module.exports = { open, split, sleep, wayland, KEYS };
