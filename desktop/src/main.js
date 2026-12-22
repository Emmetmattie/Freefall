'use strict';
const { app, BrowserWindow, Tray, Menu, globalShortcut, ipcMain, screen, dialog, safeStorage, shell, session, nativeImage, powerSaveBlocker, utilityProcess } = require('electron');
const path = require('path'), fs = require('fs'), { pathToFileURL } = require('url');
const { Agent } = require('./agent'), { Live, MODELS: VOICE_MODELS, VOICES } = require('./live'), { Computer } = require('./computer'), { Store, Memory } = require('./store');
const { LEVELS, FULL_WARNING } = require('./security'), { MODELS, check } = require('./openai');
const input = require('./input'), { Wake } = require('./wake'), { Buddy } = require('./buddy'), commands = require('./shell');

const testing = !app.isPackaged && process.argv.includes('--selftest');
if (testing) { app.commandLine.appendSwitch('use-fake-device-for-media-stream'); if (process.env.MIDAIR_MIC) app.commandLine.appendSwitch('use-file-for-fake-audio-capture', process.env.MIDAIR_MIC); }
// Settings saved when the app was called Freefall move over once.
if (!testing) { const now = app.getPath('userData'), old = path.join(app.getPath('appData'), 'Freefall'); if (!fs.existsSync(now) && fs.existsSync(old)) try { fs.renameSync(old, now); } catch {} }
if (testing) app.setPath('userData', path.join(app.getPath('temp'), 'midair-selftest-' + process.pid));
const API = testing ? process.env.MIDAIR_API : 'https://api.openai.com/v1';
const WS = testing ? process.env.MIDAIR_WS : 'wss://api.openai.com/v1/realtime';
const OPEN = 'Control+Alt+Space', TALK = 'Control+Alt+J';
const UI = path.join(__dirname, 'ui'), ICON = path.join(__dirname, '..', 'assets', 'icon.png');
const WAKE = app.isPackaged ? path.join(process.resourcesPath, 'wake') : path.join(__dirname, '..', 'wake');
let wake, buddy, buddyWin, micProblem = '', level = [0, 0, false], store, memory, panel, overlayWin, settingsWin, tray, computer, agent, quitting = false, awake = null;
const live = new Live();

if (!testing && !app.requestSingleInstanceLock()) app.quit();
app.on('second-instance', () => showPanel(true));
app.on('window-all-closed', () => {});
app.on('before-quit', () => { quitting = true; live.end(); wake?.set(false); });

function windowFor(page, o) {
  const w = new BrowserWindow({ show: false, icon: ICON, ...o, webPreferences: { preload: path.join(__dirname, 'preload.js'), contextIsolation: true, sandbox: true, nodeIntegration: false, backgroundThrottling: false, autoplayPolicy: 'no-user-gesture-required' } });
  w.setMenu(null); w.loadFile(path.join(UI, page));
  w.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  w.webContents.on('will-navigate', e => e.preventDefault());
  return w;
}
const ours = f => { try { return new URL(f.url).href.startsWith(pathToFileURL(UI).href); } catch { return false; } };

const overlay = {
  place(b) { overlayWin.setBounds(b); overlayWin.showInactive(); overlayWin.setAlwaysOnTop(true, 'screen-saver'); },
  draw(shapes, b) { this.place(b); overlayWin.webContents.send('draw', shapes); },
  text(card, b) { if (!card.text) return; this.place(b); overlayWin.webContents.send('card', card); },
  clear() { overlayWin.webContents.send('clear'); overlayWin.hide(); },
};

function showPanel(focus) {
  if (!panel.isVisible()) {
    const a = screen.getDisplayNearestPoint(screen.getCursorScreenPoint()).workArea, [w] = panel.getSize();
    panel.setPosition(Math.round(a.x + (a.width - w) / 2), a.y + (store.data.buddy ? 118 : 8));
  }
  if (focus) { panel.show(); panel.focus(); panel.webContents.send('focus'); } else panel.showInactive();
}
function stopAll() { agent.stop(); live.end(); overlay.clear(); }
/** The shortcut opens it, and stops it when it's doing something. */
function toggle() { if (agent.busy || live.state !== 'off') return stopAll(); if (panel.isVisible()) panel.hide(); else showPanel(true); }
function talk(woken) {
  if (live.state !== 'off') return live.end();
  if (!store.key) { showSettings(); return; }
  micProblem = ''; panel.webContents.send('chime'); buddy.flash('hello', 1600);
  if (!store.data.buddy) showPanel(false);
  if (!agent.busy) computer.chooseDisplay();
  const d = store.data;
  live.start({ url: WS, key: store.key, model: VOICE_MODELS[d.voiceModel] ? d.voiceModel : 'gpt-realtime-2.1-mini', voice: VOICES.includes(d.voice) ? d.voice : 'cedar', notes: [d.custom, memory.prompt()].filter(Boolean).join('\n\n'),
    woken: woken?.audio ? woken : null,
    look: d.watchScreen && d.level !== 'locked' && computer.available ? () => computer.glance() : null });
}
function send(text) { if (!agent.busy) computer.chooseDisplay(); agent.send(text); }

function showSettings() {
  if (settingsWin) { settingsWin.show(); settingsWin.focus(); return; }
  settingsWin = windowFor('settings.html', { width: 620, height: 720, title: 'Midair' });
  settingsWin.once('ready-to-show', () => settingsWin.show());
  settingsWin.on('closed', () => settingsWin = null);
}
/** Full Access takes a yes to what it gives up, asked outside the page. */
async function setLevel(l) {
  if (!LEVELS[l] || l === store.data.level) return;
  if (l === 'full') {
    const o = { type: 'warning', message: 'Turn on Full Access?', detail: FULL_WARNING, buttons: ['Cancel', 'Turn On'], defaultId: 0, cancelId: 0 };
    const r = await (settingsWin ? dialog.showMessageBox(settingsWin, o) : dialog.showMessageBox(o));
    if (r.response !== 1) return;
  }
  store.set('level', l); if (l === 'locked') live.look = null; refreshTray(); push();
}
function refreshTray() {
  if (!tray) return;
  tray.setContextMenu(Menu.buildFromTemplate([
    { label: 'Open Midair', accelerator: OPEN, click: () => showPanel(true) },
    { label: live.state === 'off' ? 'Start Talking' : 'Stop Talking', accelerator: TALK, click: () => talk() },
    { label: 'Stop Everything', click: stopAll }, { type: 'separator' },
    { label: 'Security: ' + LEVELS[store.data.level].name, submenu: Object.entries(LEVELS).map(([id, l]) => ({ label: l.name, type: 'radio', checked: store.data.level === id, click: () => setLevel(id).then(refreshTray) })) },
    { label: 'Settings…', click: showSettings }, { type: 'separator' }, { label: 'Quit Midair', click: () => app.quit() },
  ]));
}
const state = () => ({ listen: listening(), phase: agent.phase, said: agent.said, error: agent.error || live.problem, approval: agent.approval, cost: agent.cost, live: live.state, heard: live.heard, saying: live.saying, speaking: live.speaking, hasKey: !!store.key, level: LEVELS[store.data.level].name, wayland: !computer.available });
/** Listening for the name takes a key, a yes in the settings, and a working microphone. */
const wantsWake = () => store.data.wake && store.data.onboarded && !!store.key && !micProblem;
const listening = () => live.state !== 'off' || (wantsWake() && wake.ready);
function mood() {
  if (agent.approval) return ['asking', true];
  if (level[2]) return ['talking', true];
  if (live.state === 'on' && live.speaking) return ['listening', true];
  if (agent.phase !== 'idle') return [agent.phase === 'acting' ? 'working' : 'thinking', true];
  return live.state === 'off' ? ['idle', false] : ['listening', true];
}
function push() { if (quitting) return; wake.set(wantsWake()); if (!panel.isDestroyed()) panel.webContents.send('state', state()); }

const questions = {
  state,
  settings: () => ({ ...store.data, hasKey: !!store.key, secure: store.secure, levels: LEVELS, models: MODELS, voiceModels: VOICE_MODELS, voices: VOICES, facts: memory.facts, wakeProblem: wake.problem || micProblem, wayland: !computer.available, open: OPEN, talk: TALK, loginItem: process.platform === 'win32' ? app.getLoginItemSettings().openAtLogin : null }),
  async saveKey(k) { k = String(k || '').trim(); try { await check({ base: API, key: k, model: store.data.model }); } catch (e) { return e.message; } store.setKey(k); push(); return ''; },
  removeKey() { store.setKey(''); push(); },
  async set(k, v) {
    if (k === 'level') await setLevel(v);
    else if (k === 'loginItem') { if (app.isPackaged) app.setLoginItemSettings({ openAtLogin: !!v }); }
    else if (k === 'model' ? MODELS[v] : k === 'voiceModel' ? VOICE_MODELS[v] : k === 'voice' ? VOICES.includes(v) : true) { store.set(k, v); if (k === 'wake') { micProblem = ''; wake.crashes = 0; } push(); }
  },
  forget(f) { if (memory.facts.includes(f)) memory.save(memory.facts.filter(x => x !== f)); },
};
const orders = {
  send: t => { send(t); panel.hide(); showPanel(false); },   // hiding first hands the keyboard back to the app behind
  answer: ok => agent.answer(ok === true), stop: stopAll, talk: () => talk(), settings: showSettings, hide: () => { stopAll(); panel.hide(); },
  fresh: () => { live.end(); agent.reset(); },
  size: h => { const [w] = panel.getSize(); panel.setResizable(true); panel.setSize(w, Math.max(90, Math.min(700, Math.round(h) || 90))); panel.setResizable(false); },
  mic: b => { if (live.state !== 'off') live.hear(b); else wake.feed(b); }, level: (out, mic, talking) => { level = [Number(out) || 0, Number(mic) || 0, talking === true]; buddyWin.webContents.send('level', level[0], level[1]); }, buddyGone: () => buddy.gone(), micChanged: () => { micProblem = ''; push(); }, cut: (item, ms) => live.wasCut(String(item), Number(ms)), micFailed: why => { micProblem = 'Could not use the microphone: ' + why; if (live.state !== 'off') live.fail(micProblem); push(); },
  link: u => { if (u === 'keys') shell.openExternal('https://platform.openai.com/api-keys'); },
  done: w => { store.set('wake', w === true); store.set('onboarded', true); push(); settingsWin?.close(); showPanel(true); },
  overlayEmpty: () => overlayWin.hide(),
};

app.whenReady().then(async () => {
  store = new Store(app.getPath('userData'), safeStorage); memory = new Memory(app.getPath('userData'));
  // Only Midair's own pages get the microphone; nothing gets anything else.
  session.defaultSession.setPermissionRequestHandler((wc, p, cb, d) => cb(p === 'media' && wc === panel?.webContents && !(d.mediaTypes || []).includes('video')));
  session.defaultSession.setPermissionCheckHandler((wc, p) => p === 'media' && wc === panel?.webContents);
  ipcMain.handle('ask', (e, what, ...a) => ours(e.senderFrame) && Object.hasOwn(questions, what) ? questions[what](...a) : null);
  ipcMain.on('tell', (e, what, ...a) => { if (ours(e.senderFrame) && Object.hasOwn(orders, what)) orders[what](...a); });

  panel = windowFor('panel.html', { width: 440, height: 130, frame: false, resizable: false, maximizable: false, fullscreenable: false, skipTaskbar: true, alwaysOnTop: true, title: 'Midair', backgroundColor: '#1d1d20' });
  panel.setAlwaysOnTop(true, 'pop-up-menu'); panel.setContentProtection(true);   // on Windows this keeps it out of screenshots
  panel.on('close', e => { if (!quitting) { e.preventDefault(); panel.hide(); } });
  overlayWin = windowFor('overlay.html', { frame: false, transparent: true, hasShadow: false, focusable: false, skipTaskbar: true, resizable: false, alwaysOnTop: true, title: 'Midair drawing' });
  overlayWin.setIgnoreMouseEvents(true); overlayWin.setContentProtection(true);

  buddyWin = windowFor('buddy.html', { width: 260, height: 132, frame: false, transparent: true, hasShadow: false, focusable: false, skipTaskbar: true, resizable: false, alwaysOnTop: true, title: 'Midair buddy' });
  buddyWin.setIgnoreMouseEvents(true); buddyWin.setContentProtection(true);

  let backend = null; try { backend = input.open(); } catch (e) { console.error(e.message); }
  computer = new Computer({ input: backend, overlay, panel: () => panel });
  agent = new Agent({ settings: () => ({ ...store.data, key: store.key, base: API }), computer, memory, shell: commands, trash: p => shell.trashItem(p) });
  wake = new Wake((f, a) => utilityProcess.fork(f, a, { serviceName: 'Midair listener' }), WAKE);
  buddy = new Buddy({ window: buddyWin, mood, enabled: () => store.data.buddy, wiggleOn: () => store.data.wiggle && computer.available, quiet: () => agent.phase === 'acting', canSee: () => computer.canDraw });
  wake.on('change', push); wake.on('wake', audio => { if (live.state === 'off') talk({ audio, floor: wake.floor }); });
  buddy.on('wiggle', () => { if (live.state === 'off') talk(); else buddy.flash('hello', 1200); });
  buddy.on('pushed', () => live.end());
  let pushing = null;
  const changed = () => { pushing ??= setTimeout(() => { pushing = null; push(); }, 30); };
  agent.on('change', () => {
    changed();
    if (agent.busy && awake === null) awake = powerSaveBlocker.start('prevent-display-sleep'); else if (!agent.busy && awake !== null) { powerSaveBlocker.stop(awake); awake = null; }
    if (agent.approval && agent.approval !== agent.told) live.tell("The agent is waiting for the user to click Allow or Don't allow for: " + agent.approval);
    if (agent.error && agent.error !== agent.toldError) live.tell('The agent hit a problem and stopped: ' + agent.error);
    if (agent.approval || agent.error) showPanel(false);
    if (agent.error && agent.error !== agent.toldError) buddy.flash('confused', 3000);
    agent.told = agent.approval; agent.toldError = agent.error;
  });
  agent.on('finished', () => buddy.flash('happy', 2500));
  agent.on('finished', t => live.tell('The computer agent finished and reports: ' + t));
  live.on('change', changed); live.on('task', send); live.on('stop', () => agent.stop()); live.on('text', c => computer.showText(c.text, c.color, c.background)); live.on('cost', c => agent.addCost(c));
  live.on('play', (item, pcm) => panel.webContents.send('play', item, pcm)); live.on('cut', () => panel.webContents.send('cut')); live.on('ended', () => { level = [0, 0, false]; wake.reset(); if (live.problem) { buddy.flash('confused', 3000); showPanel(false); } refreshTray(); });
  setInterval(() => live.idle(300, agent.busy), 15_000);
  setInterval(() => { if ((agent.busy || live.state !== 'off') && computer.escTwice()) stopAll(); }, 40);

  if (testing) return require('../test/selftest')({ agent, live, wake, buddy, buddyWin, push, orders, computer, store, memory, panel, overlayWin, showPanel, showSettings, settings: () => settingsWin, windowFor, questions });
  try { tray = new Tray(nativeImage.createFromPath(ICON).resize({ width: 22, height: 22 })); tray.setToolTip('Midair'); tray.on('click', () => showPanel(true)); refreshTray(); } catch (e) { console.error('No tray: ' + e.message); }
  const missed = [[OPEN, toggle], [TALK, () => talk()]].filter(([k, f]) => !globalShortcut.register(k, f));
  if (missed.length) console.error('Shortcuts already in use: ' + missed.map(m => m[0]).join(', '));
  console.log('Midair is ready. Screen control: ' + (computer.available ? 'on' : 'off'));
  // The build checks use this: does the listener load in the installed app?
  if (process.argv.includes('--check-wake')) { const w = new Wake(wake.fork, WAKE); w.on('change', () => console.log('Wake word: ' + (w.ready ? 'ready' : 'failed'))); w.set(true); }
  push();
  if (store.data.onboarded && store.key) showPanel(true); else showSettings();
});
