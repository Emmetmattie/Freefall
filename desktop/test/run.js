'use strict';
// Runs the app against the stand-in server, really moving the mouse and typing.
const { spawn } = require('child_process'), { start } = require('./mock'), http = require('http');
(async () => {
  const m = await start();
  // Lets the app's self-test read what the server received.
  const log = http.createServer((_, r) => r.end(JSON.stringify({ requests: m.requests.length, heard: m.heard.map(e => ({ ...e, audio: undefined, item: e.item && { type: e.item.type, role: e.item.role, kinds: e.item.content?.map(c => c.type) } })) })));
  await new Promise(d => log.listen(0, '127.0.0.1', d));
  const p = spawn(require('electron'), ['.', '--selftest', ...(process.platform === 'linux' ? ['--no-sandbox'] : [])], { stdio: ['ignore', 'pipe', 'inherit'], env: { ...process.env, FREEFALL_MIC: require('fs').existsSync(require('path').join(__dirname, 'jarvis.wav')) ? require('path').join(__dirname, 'jarvis.wav') : '', FREEFALL_API: m.api, FREEFALL_WS: m.ws, FREEFALL_LOG: `http://127.0.0.1:${log.address().port}` } });
  const t = setTimeout(() => { console.error('Timed out.'); p.kill(); process.exit(1); }, 240_000);
  p.stdout.on('data', d => {
    process.stdout.write(d); if (!String(d).includes('QUITTING')) return;
    setTimeout(() => { console.log('FAIL  it did not quit'); if (process.platform === 'win32') console.log(String(require('child_process').execSync('powershell -NoProfile -Command "Get-CimInstance Win32_Process -Filter \\"name=\'electron.exe\'\\" | Select-Object ProcessId,ParentProcessId,CommandLine | Format-List"'))); p.kill(); process.exit(1); }, 10_000).unref();
  });
  p.on('exit', c => { clearTimeout(t); process.exit(c ?? 1); });
})();
