'use strict';
const { app, BrowserWindow, desktopCapturer, screen } = require('electron');
const fs = require('fs'), path = require('path'), os = require('os');
const sleep = ms => new Promise(r => setTimeout(r, ms));
const OUT = path.join(__dirname, '..', 'shots');

module.exports = async ({ agent, live, wake, buddy, buddyWin, push, orders, computer, store, panel, overlayWin, showPanel, showSettings, settings, questions }) => {
  let failed = 0;
  const ok = (name, good, detail) => { console.log(`${good ? 'PASS' : 'FAIL'}  ${name}${good ? '' : '  → ' + JSON.stringify(detail)}`); if (!good) failed++; };
  const until = async (f, ms = 15000) => { const end = Date.now() + ms; while (Date.now() < end) { const v = await f(); if (v) return v; await sleep(50); } return false; };
  const shoot = async name => { for (const w of [panel, overlayWin, buddyWin]) w.setContentProtection(false); await sleep(500); const d = screen.getPrimaryDisplay(); const [s] = await desktopCapturer.getSources({ types: ['screen'], thumbnailSize: { width: Math.round(d.bounds.width * d.scaleFactor), height: Math.round(d.bounds.height * d.scaleFactor) } }); fs.writeFileSync(path.join(OUT, name + '.png'), s.thumbnail.toPNG()); for (const w of [panel, overlayWin, buddyWin]) w.setContentProtection(true); };
  const did = async (steps, answer) => {
    agent.reset(); await sleep(50); agent.send(JSON.stringify(steps));
    const asked = [];
    await until(() => { if (agent.approval) { asked.push(agent.approval); agent.answer(answer); } return !agent.busy; }, 40000);
    return asked;
  };
  const pc = (...actions) => ({ type: 'computer_call', id: 'cu_' + Math.random().toString(36).slice(2), call_id: 'c' + Math.random().toString(36).slice(2), actions });
  const fn = (name, a) => ({ type: 'function_call', name, call_id: 'f' + Math.random().toString(36).slice(2), arguments: JSON.stringify(a) });
  const outputs = () => agent.history.filter(i => i.type === 'function_call_output').map(i => i.output);
  fs.mkdirSync(OUT, { recursive: true });
  const folder = fs.mkdtempSync(path.join(os.homedir(), 'freefall-test-'));
  try {
    ok('screen control is available', computer.available);
    showSettings(); const t0 = Date.now(); ok('the window opens', await until(() => settings().isVisible())); console.log('INFO  opened after', Date.now() - t0, 'ms'); await sleep(1500);
    const wc = settings().webContents;
    ok('settings page fills in', await wc.executeJavaScript(`document.querySelectorAll('#levels button').length === 4 && document.getElementById('model').options.length > 0 && !document.getElementById('welcome').hidden`));
    await shoot('1-welcome');
    ok('a bad key is refused', /rejected/.test(await questions.saveKey('wrong')) && !store.key);
    ok('a good key is saved', await questions.saveKey('test-key') === '' && store.key === 'test-key');
    console.log('INFO  key store available:', store.secure);
    if (store.secure) ok('the key on disk is encrypted', !fs.readFileSync(store.keyFile).includes('test-key'));
    settings().close();

    const t = new BrowserWindow({ x: 60, y: 260, width: 700, height: 400, title: 'Target' });
    await t.loadURL('data:text/html,' + encodeURIComponent(`<body style="margin:0;height:3000px"><button id=b style="position:fixed;left:0;top:0;width:700px;height:60px">Button</button><textarea id=a style="position:fixed;left:20px;top:90px;width:500px;height:150px"></textarea><script>window.log=[];for(const e of ['click','dblclick','contextmenu'])b.addEventListener(e,x=>log.push(e+(x.ctrlKey?'+ctrl':'')));let d=null;onmousedown=e=>d=e.clientX;onmouseup=e=>log.push('drag '+Math.round(e.clientX-d))</script>`));
    showPanel(false); await sleep(800);
    const js = s => t.webContents.executeJavaScript(s), log = () => js('JSON.stringify(log.splice(0))').then(JSON.parse);
    await computer.screenshot();
    const at = (x, y) => { const c = t.getContentBounds(), d = computer.display.bounds; return { x: Math.round((c.x + x - d.x) / computer.scale), y: Math.round((c.y + y - d.y) / computer.scale) }; };
    const text = 'Hello, World! {x}=#5 @home\nñ é 日本 → 🙂 "quotes"';
    await did([[pc({ type: 'click', button: 'left', ...at(200, 150) }, { type: 'type', text })]]);
    await sleep(300);
    ok('clicks and types, with accents and emoji', await js('a.value') === text, [await js('a.value'), agent.error]);
    ok('finishes without an error', agent.said === 'Done.' && !agent.error, [agent.said, agent.error]);
    ok('counts the cost', agent.cost > 0, agent.cost);
    await did([[pc({ type: 'keypress', keys: ['CTRL', 'A'] }, { type: 'type', text: 'new' })]]); await sleep(200);
    ok('shortcuts work', await js('a.value') === 'new', await js('a.value'));
    await did([[pc({ type: 'keypress', keys: ['SHIFT', 'LEFT'] }, { type: 'keypress', keys: ['BACKSPACE'] }, { type: 'keypress', keys: ['ENTER'] })]]); await sleep(200);
    ok('special keys work', await js('a.value') === 'ne\n', await js('a.value'));
    await log();
    await did([[pc({ type: 'click', button: 'left', ...at(600, 30) }, { type: 'click', button: 'left', keys: ['CTRL'], ...at(600, 30) }, { type: 'click', button: 'right', ...at(600, 30) })]]); await sleep(300);
    let l = await log(); ok('left, held-key and right clicks', l.includes('click') && l.includes('click+ctrl') && l.includes('contextmenu'), l);
    await did([[pc({ type: 'keypress', keys: ['ESC'] }, { type: 'double_click', ...at(600, 30) })]]); await sleep(300);
    l = await log(); ok('double-clicks', l.includes('dblclick'), l);
    await did([[pc({ type: 'drag', path: [at(560, 300), at(580, 310), at(660, 320)] })]]); await sleep(300);
    l = await log(); ok('drags', l.some(x => /^drag (9\d|10\d|110)$/.test(x)), l);
    await did([[pc({ type: 'scroll', ...at(600, 300), scroll_x: 0, scroll_y: 400 })]]); await sleep(800);
    ok('scrolls down', await js('scrollY') > 50, await js('scrollY'));
    const b = t.getContentBounds(); panel.setPosition(b.x + 100, b.y - 20); await sleep(400); await log();
    await did([[pc({ type: 'click', button: 'left', ...at(200, 30) })]]); await sleep(300);
    l = await log(); ok('clicks through its own window', l.includes('click'), l);
    panel.setPosition(400, 8); await sleep(200);

    await did([[fn('draw', { shapes: [{ kind: 'circle', ...at(150, 80), x2: at(400, 200).x, y2: at(400, 200).y }, { kind: 'arrow', ...at(600, 300), x2: at(420, 180).x, y2: at(420, 180).y, color: 'yellow' }, { kind: 'text', ...at(520, 300), text: 'Click here', color: 'green' }] }), fn('show_text', { text: 'Trains: 8:15, 8:45, 9:15', color: 'yellow' })]]);
    await sleep(600); await shoot('2-drawing');
    if (!computer.canDraw) ok('no drawing without transparency, and text in a small window', /^Failed/.test(outputs()[0]) && overlayWin.isVisible() && overlayWin.getBounds().width <= 640, [outputs(), overlayWin.getBounds()]);
    else ok('draws on the screen', await overlayWin.webContents.executeJavaScript(`document.querySelectorAll('ellipse,path,text').length`) === 3 && overlayWin.isVisible());
    computer.clear();

    const f = path.join(folder, 'a.txt');
    let asked = await did([[fn('write_file', { path: f, content: 'one' })], [fn('run_command', { command: process.platform === 'win32' ? 'Write-Output ("é" + (40+2)); exit 3' : 'echo é$((40+2)); exit 3' })]], true);
    ok('asks before files and commands', asked.length === 2, asked);
    ok('writes files', fs.readFileSync(f, 'utf8') === 'one');
    ok('runs commands', /é42/.test(outputs().at(-1)) && /exit code 3/.test(outputs().at(-1)), outputs());
    await did([[fn('write_file', { path: f, content: 'two' })]], true);
    ok('replacing a file keeps the old one in the trash', fs.readFileSync(f, 'utf8') === 'two' && /trash/.test(outputs().at(-1)), outputs());
    await did([[fn('trash_file', { path: f })]], false); ok('"Don\'t allow" means no', fs.existsSync(f), outputs());
    store.data.level = 'locked'; await did([[fn('run_command', { command: 'echo hi' })]], true); ok('Super Secure turns commands off', /Turned off/.test(outputs().at(-1)), outputs());
    store.data.level = 'full'; asked = await did([[fn('trash_file', { path: f })]], false); ok('Full Access never asks', !asked.length && !fs.existsSync(f), [asked, outputs()]);
    store.data.level = 'balanced';

    agent.reset(); agent.send(JSON.stringify([[pc(...Array(12).fill({ type: 'wait' }))]])); await until(() => agent.phase === 'acting'); await sleep(300);
    for (let i = 0; i < 2; i++) { computer.input.key('ESC', true); await sleep(90); computer.input.key('ESC', false); await sleep(90); }
    ok('Esc twice stops it', await until(() => agent.phase === 'idle' && agent.said === 'Stopped.', 3000), [agent.phase, agent.said]);

    const server = async () => (await fetch(process.env.FREEFALL_LOG)).json();
    agent.reset(); await panel.webContents.executeJavaScript(`document.getElementById('talk').click()`);
    ok('voice chat connects', await until(() => live.state === 'on'), [live.state, live.problem]);
    const heard = async p => until(async () => (await server()).heard.find(p), 10000);
    ok('the microphone is sent', await heard(e => e.type === 'input_audio_buffer.append'), live.problem);
    ok('the screen goes with what you say', await heard(e => e.item?.kinds?.includes('input_image')), live.problem);
    ok('voice hands work over and gets news back', await heard(e => e.item?.role === 'system'), agent.said);
    const cut = await heard(e => e.type === 'conversation.item.truncate');
    ok('talking over it stops the reply', cut && cut.audio_end_ms > 100 && cut.audio_end_ms < 1900, cut);
    panel.hide(); showPanel(false); await sleep(300); { const p = panel.getBounds(), b = buddyWin.getBounds(); ok('its window opens below the little guy', buddyWin.isVisible() && p.y >= b.y + 108, { p, b }); }
    await shoot('3-voice');
    await panel.webContents.executeJavaScript(`document.getElementById('hide').click()`); await sleep(300);
    ok('hiding ends the chat', live.state === 'off' && !panel.isVisible(), live.state);

    const b0 = screen.getPrimaryDisplay().bounds, mid = b0.x + b0.width / 2, point = (x, y) => { const p = screen.dipToScreenPoint({ x: Math.round(x), y: Math.round(y) }); computer.input.move(p.x, p.y); };
    const wiggle = async y => { for (let i = 0; i < 7; i++) for (let k = 0; k < 4; k++) { point(mid + (i % 2 ? 30 - k * 20 : -30 + k * 20), y); await sleep(25); } };
    agent.reset(); await wiggle(300); await sleep(300); ok('wiggling elsewhere does nothing', live.state === 'off');
    await wiggle(2); ok('wiggling at the top middle starts a chat', await until(() => live.state === 'on', 5000), [live.state, live.problem, screen.getCursorScreenPoint()]);
    point(mid + 300, 400); await sleep(1500); ok('the little guy comes out', buddy.shown && buddyWin.isVisible());
    await shoot('4-buddy');
    for (let y = 300; y >= 0; y -= 12) { point(mid, y); await sleep(20); } point(mid, 0);
    ok('pushing him up ends the chat', await until(() => live.state === 'off', 2000), live.state); ok('and he goes away', await until(() => !buddyWin.isVisible(), 4000));

    if (process.env.FREEFALL_MIC) {
      const before = (await server()).heard.filter(e => e.type === 'session.update').length;
      ok('it does not listen until told to', !wake.proc); orders.done(true); panel.hide();
      ok('the listener starts', await until(() => wake.ready, 15000), wake.problem);
      ok('"Jarvis" starts a chat', await until(() => live.state === 'on', 25000), [wake.problem, live.problem]);
      const h = (await server()).heard; let n = 0, i = h.findIndex(e => e.type === 'session.update' && ++n === before + 1);
      ok('the request said with it is passed on', h.slice(i + 1, i + 8).every(e => e.type === 'input_audio_buffer.append'), h.slice(i, i + 8).map(e => e.type));
      live.end(); await questions.set('wake', false); ok('turning it off stops the microphone', await until(() => !wake.proc && !questions.state().listen, 2000));
    } else ok('a recording of "Jarvis" to test with', !process.env.CI);
  } catch (e) { ok('no crash', false, e.stack); try { await shoot('crash'); } catch {} }
  fs.rmSync(folder, { recursive: true, force: true });
  console.log(failed ? `${failed} failed` : 'All passed'); 
  if (failed) return app.exit(1);
  // The way people quit: it has to be gone within a few seconds, or run.js reports it.
  process.on('uncaughtException', e => console.log('AFTER QUIT', e.stack)); for (const e of ['before-quit', 'will-quit', 'quit']) app.on(e, () => console.log('INFO ', e));
  console.log('QUITTING'); app.quit();
};
