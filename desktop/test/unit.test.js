'use strict';
const test = require('node:test'), assert = require('node:assert/strict'), fs = require('fs'), os = require('os'), path = require('path');
const { pathRisk, shown } = require('../src/security'), files = require('../src/files'), shell = require('../src/shell'), { split } = require('../src/input');
const { Store, Memory } = require('../src/store'), { Agent, tools } = require('../src/agent'), { BLANK, cost } = require('../src/openai'), { start, KEY } = require('./mock');
const win = process.platform === 'win32', tmp = () => fs.mkdtempSync(path.join(os.tmpdir(), 'ff-')), trash = async p => fs.renameSync(p, p + '.trashed');

test('private and system paths are noticed', () => {
  for (const p of ['~/.ssh/id_rsa', '~/project/.env', '~/.aws/credentials', '\\\\server\\share\\x', '//server/share', '~/../../etc/shadow', ...(win ? ['~/AppData/Local/Google/Chrome/User Data/Default/Login Data', '~/AppData/Roaming/Freefall/key.bin', '~/project/.ENV', '~/project/.env.', '~/a.txt:hidden'] : ['~/.config/google-chrome/Default', '~/.config/Freefall/key.bin', '~/.bash_history', '/proc/self/environ'])]) assert.ok(win && p.includes('etc') || pathRisk(p, false), p);
  for (const p of win ? ['C:\\Windows\\x', '~/AppData/Roaming/Microsoft/Windows/Start Menu/Programs/Startup/a.bat'] : ['~/.bashrc', '/etc/hosts', '~/.config/autostart/a.desktop', '/usr/bin/x']) { assert.ok(pathRisk(p, true), p); }
  for (const p of ['~', '~/Documents/a.txt', '~/Downloads', '~/environment.md']) assert.equal(pathRisk(p, true), null, p);
});
test('links cannot hide where a file leads', { skip: win }, () => {
  const d = tmp(), s = path.join(d, '.ssh'); fs.mkdirSync(s); fs.symlinkSync(s, path.join(d, 'pics'));
  assert.ok(pathRisk(path.join(d, 'pics', 'new.txt'), true));
});
test('long text says it was cut', () => assert.match(shown('x'.repeat(50), 10), /40 more characters/));
test('files', async () => {
  const d = tmp(), f = path.join(d, 'a b.txt'), run = (n, a) => files.run(n, a, trash);
  assert.match(await run('write_file', { path: f, content: 'one' }), /Wrote 3/); assert.equal(await run('read_file', { path: f }), 'one');
  assert.match(await run('write_file', { path: f, content: ' two', append: true }), /Added/); assert.equal(await run('read_file', { path: f }), 'one two');
  assert.match(await run('write_file', { path: f, content: 'x' }), /trash/); assert.equal(fs.readFileSync(f + '.trashed', 'utf8'), 'one two');
  await run('make_folder', { path: path.join(d, 'sub') }); assert.match(await run('move_file', { from: f, to: path.join(d, 'sub') }), /Moved/);
  assert.match(await run('search_files', { path: d, query: 'A B' }), /a b\.txt/); assert.match(await run('list_files', { path: d }), /sub\//);
  assert.match(await run('read_file', { path: path.join(d, 'none') }), /^Failed/);
  fs.writeFileSync(path.join(d, 'bin'), Buffer.from([1, 0, 2])); assert.match(await run('read_file', { path: path.join(d, 'bin') }), /not a text file/);
});
test('commands', async () => {
  assert.match(await shell.run('echo hello'), /^hello\s+\(exit code 0\)$/); assert.match(await shell.run('exit 4'), /exit code 4/);
  const t = Date.now(); assert.match(await shell.run(win ? 'Start-Sleep 30' : 'sleep 30', { timeout: 1 }), /stopped after 1 s/); assert.ok(Date.now() - t < 10000);
  assert.equal(shell.pick([{ name: 'Firefox ESR' }, { name: 'Fire' }], 'firefox').name, 'Firefox ESR');
});
test('keys split into held and pressed', () => assert.deepEqual(split(['CTRL', 'shift', 'P']), [['CTRL', 'shift'], ['P']]));
test('the key is encrypted, or not written at all', () => {
  const d = tmp(), safe = on => ({ isEncryptionAvailable: () => on, getSelectedStorageBackend: () => 'gnome_libsecret', encryptString: s => Buffer.from(s).map(b => b ^ 1), decryptString: b => Buffer.from(b.map(x => x ^ 1)).toString() });
  new Store(d, safe(true)).setKey('abc123'); assert.ok(!fs.readFileSync(path.join(d, 'key.bin')).includes('abc123')); assert.equal(new Store(d, safe(true)).key, 'abc123');
  const e = tmp(), s = new Store(e, safe(false)); s.setKey('abc'); assert.equal(s.key, 'abc'); assert.ok(!fs.existsSync(path.join(e, 'key.bin')));
});
test('memory', () => { const m = new Memory(tmp()); assert.equal(m.add(' likes  tea '), 'Remembered.'); assert.equal(m.add('Likes tea'), 'Already remembered.'); assert.match(m.prompt(), /likes tea/); assert.equal(m.remove('TEA'), 'Forgot 1.'); assert.equal(m.prompt(), ''); });
test('tools follow the security level', () => {
  const n = level => tools({ level, webSearch: true, screen: true }).map(t => t.name || t.type);
  assert.ok(!n('locked').includes('run_command') && !n('locked').includes('web_search')); assert.ok(!n('full').includes('ask_permission') && n('full').includes('run_command')); assert.ok(n('balanced').includes('ask_permission'));
});
test('prices', () => assert.equal(cost('gpt-6.1-terra', { input_tokens: 1e6, input_tokens_details: { cached_tokens: 5e5 }, output_tokens: 1e6 }), 5.525));

async function agentWith(level, over = {}) {
  const m = await start(), acts = [], ran = [];
  const computer = { available: true, clear() {}, draw() {}, showText() {}, async screenshot() { return { url: 'data:image/jpeg;base64,AAAA' }; }, async perform(a) { acts.push(a.type); }, takenOver: () => false, async settle() {}, async openURL() { return 'Opened.'; } };
  const a = new Agent({ settings: () => ({ key: KEY, base: m.api, level, model: 'gpt-6.1-terra', effort: 'low', webSearch: true, pauseEvery: 0, custom: '', ...over }), computer, memory: new Memory(tmp()), shell: { async run(c) { ran.push(c); return 'ok'; }, async openApp() { return 'Opened.'; } }, trash });
  const asked = [];
  const go = (steps, answer = true) => new Promise(done => { const f = () => { if (a.approval) { asked.push(a.approval); queueMicrotask(() => a.answer(answer)); } if (!a.busy) { a.off('change', f); done(); } }; a.on('change', f); a.send(JSON.stringify(steps)); });
  return { a, m, acts, ran, asked, go };
}
const pc = (o = {}) => ({ type: 'computer_call', id: 'cu_1', call_id: 'c1', actions: [{ type: 'click', x: 1, y: 2 }], ...o }), cmd = { type: 'function_call', call_id: 'f1', name: 'run_command', arguments: '{"command":"ls"}' };
test('a full round, twice, keeps the history valid', async () => {
  const x = await agentWith('balanced'); await x.go([[{ type: 'reasoning', id: 'r', encrypted_content: 'e' }, pc()], [cmd]]);
  assert.equal(x.a.error, ''); assert.deepEqual(x.acts, ['click']); assert.deepEqual(x.ran, ['ls']); assert.equal(x.asked.length, 1);
  await x.go([[pc({ call_id: 'c2' })]]); assert.equal(x.a.error, ''); assert.equal(x.a.said, 'Done.'); x.m.close();
});
test('who gets asked', async () => {
  for (const [level, n] of [['full', 0], ['balanced', 1], ['ask', 2]]) { const x = await agentWith(level); await x.go([[pc()], [cmd]]); assert.equal(x.asked.length, n, level); x.m.close(); }
  const x = await agentWith('ask'); await x.go([[pc()], [cmd]], false); assert.deepEqual([x.acts, x.ran, x.a.error], [[], [], '']); x.m.close();
});
test("OpenAI's own safety check pauses even Full Access", async () => {
  const x = await agentWith('full'); await x.go([[pc({ pending_safety_checks: [{ id: 's', code: 'c', message: 'odd' }] })]], false);
  assert.equal(x.asked.length, 1); assert.deepEqual(x.acts, []); x.m.close();
});
test('the spending pause', async () => { const x = await agentWith('full', { pauseEvery: 0.001 }); await x.go([[pc()], [cmd]], false); assert.match(x.asked[0], /Keep going/); assert.deepEqual(x.ran, []); x.m.close(); });
test('stopping mid-step, then asking again', async () => {
  const x = await agentWith('balanced'); x.a.send(JSON.stringify([[cmd]])); await new Promise(d => x.a.on('change', () => x.a.approval && d())); x.a.stop(); assert.equal(x.a.said, 'Stopped.');
  await x.go([[pc({ call_id: 'c9' })]]); assert.equal(x.a.error, ''); assert.deepEqual(x.ran, []); x.m.close();
});
test('old screenshots are blanked', () => { const a = new Agent({}); for (let i = 0; i < 45; i++) a.history.push({ type: 'computer_call_output', call_id: '' + i, output: { image_url: 'x' } }); a.prune(); assert.equal(a.history.filter(i => i.output.image_url !== BLANK).length, 8); });
test('a wrong key is explained', async () => { const x = await agentWith('full', { key: 'nope' }); await x.go([[]]); assert.match(x.a.error, /rejected the API key/); x.m.close(); });

const { Wiggle, Push } = require('../src/wiggle'), { Live } = require('../src/live');
test('a wiggle counts; a pass, a tremble or a slow drift does not', () => {
  const go = (xs, gap = 20, zone = true) => { const w = new Wiggle(); return xs.filter((x, i) => w.feed(x, i * gap, zone)).length; };
  const shake = (size, n) => Array.from({ length: n * 4 }, (_, i) => { const k = i % 4, s = size / 4; return Math.floor(i / 4) % 2 ? size - k * s : k * s; });
  assert.equal(go(shake(60, 8)), 1); assert.equal(go(shake(8, 12)), 0); assert.equal(go(shake(60, 8), 200), 0); assert.equal(go(shake(60, 8), 20, false), 0); assert.equal(go([...Array(60).keys()].map(i => i * 10)), 0);
});
test('pushing up into the little guy', () => {
  const go = pts => { const p = new Push(180, 108); return pts.map(([x, y]) => p.feed(x, y, true)); };
  assert.equal(go([[0, 200], [0, 100], [0, 50], [0, 2]]).at(-1), 'in'); assert.equal(go([[0, 200], [0, 100], [0, 120]]).at(-1), null);
  assert.ok(go([[200, 200], [200, 100], [200, 2]]).every(v => v === null)); assert.ok(go([[-300, 60], [0, 60], [0, 2]]).every(v => v === null));   // from the side
});
test('words said while connecting are kept, and a bare "Jarvis" gets a greeting', async () => {
  const loud = Buffer.alloc(4800); for (let i = 0; i < 2400; i++) loud.writeInt16LE(i % 2 ? 4000 : -4000, i * 2); const quiet = Buffer.alloc(4800);
  for (const [early, sent, greeted] of [[Array(8).fill(loud), 9, false], [[loud, loud, quiet, quiet], 0, false], [[loud, loud, ...Array(13).fill(quiet)], 0, true]]) {
    const m = await start(), l = new Live(); l.start({ url: m.ws, key: KEY, model: 'gpt-realtime-2.1-mini', voice: 'cedar', notes: '', look: null, woken: { audio: [loud], floor: 20 } });
    for (const p of early) l.hear(p); await new Promise(d => l.on('change', () => l.state === 'on' && d())); await new Promise(d => setTimeout(d, 150));
    assert.equal(m.heard.filter(e => e.type === 'input_audio_buffer.append').length, sent); assert.equal(m.heard.some(e => e.item?.role === 'system' && /Greet/.test(e.item.content[0].text)), greeted); l.end(); m.close();
  }
});
