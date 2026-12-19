'use strict';
const { spawn } = require('child_process');
const fs = require('fs'), path = require('path'), os = require('os');
const { resolvePath } = require('./security');
const MAX = 20_000, win = process.platform === 'win32';

/** Runs a command with no input and a time limit: PowerShell on Windows, bash on Linux. */
function run(command, { cwd, timeout = 120 } = {}) {
  return new Promise(done => {
    const s = Math.min(Math.max(Number(timeout) || 120, 1), 600);
    const [bin, args] = win
      ? ['powershell.exe', ['-NoLogo', '-NoProfile', '-NonInteractive', '-Command', '[Console]::OutputEncoding=[Text.Encoding]::UTF8; ' + command + '\nif ($null -ne $LASTEXITCODE) { exit $LASTEXITCODE }']]
      : ['/bin/bash', ['-lc', command]];
    let p;
    try { p = spawn(bin, args, { cwd: resolvePath(cwd), stdio: ['ignore', 'pipe', 'pipe'], windowsHide: true, detached: !win }); } catch (e) { return done('Failed to start: ' + e.message); }
    let out = '', late = false, finished = false;
    const add = d => { if (out.length < MAX * 4) out += d; };
    p.stdout.setEncoding('utf8').on('data', add); p.stderr.setEncoding('utf8').on('data', add);
    const timer = setTimeout(() => {
      late = true;
      if (win) spawn('taskkill', ['/pid', String(p.pid), '/T', '/F'], { windowsHide: true }); else try { process.kill(-p.pid, 'SIGKILL'); } catch {}
    }, s * 1000);
    const end = status => {
      if (finished) return; finished = true; clearTimeout(timer);
      if (out.length > MAX) out = out.slice(0, MAX / 2) + '\n…[output cut]…\n' + out.slice(-MAX / 2);
      done(out ? `${out}\n(${status})` : `(no output, ${status})`);
    };
    p.on('error', e => end('failed to start: ' + e.message));
    // "exit", not "close": a program left running in the background would hold the pipe open.
    p.on('exit', code => setTimeout(() => end(late ? `stopped after ${s} s` : `exit code ${code}`), 150));
  });
}

const exec = (bin, args, env) => new Promise(done => {
  const p = spawn(bin, args, { stdio: ['ignore', 'pipe', 'ignore'], windowsHide: true, env: { ...process.env, ...env } });
  let o = ''; p.stdout.setEncoding('utf8').on('data', d => o += d); p.on('error', () => done(null)); p.on('close', c => done(c === 0 ? o : null));
});

/** Best match for an app's name: exact, then starts with, then contains. */
function pick(list, name) {
  const n = name.trim().toLowerCase(); if (!n) return null;
  return list.find(a => a.name.toLowerCase() === n) || list.find(a => a.name.toLowerCase().startsWith(n)) || list.find(a => a.name.toLowerCase().includes(n)) || null;
}
async function openApp(name) {
  if (win) {
    const j = await exec('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', '[Console]::OutputEncoding=[Text.Encoding]::UTF8; ConvertTo-Json @(Get-StartApps)']);
    let apps = []; try { apps = [].concat(JSON.parse(j)).map(a => ({ name: a.Name, id: a.AppID })); } catch {}
    const a = pick(apps, name); if (!a) return `No app called ${name} was found.`;
    spawn('explorer.exe', ['shell:AppsFolder\\' + a.id], { detached: true, stdio: 'ignore' }).unref();
    return `Opened ${a.name}. Take a screenshot to see it.`;
  }
  const dirs = [path.join(os.homedir(), '.local/share'), ...(process.env.XDG_DATA_DIRS || '/usr/local/share:/usr/share:/var/lib/snapd/desktop:/var/lib/flatpak/exports/share').split(':')];
  const apps = [];
  for (const d of dirs) {
    let files = []; try { files = fs.readdirSync(path.join(d, 'applications')); } catch { continue; }
    for (const f of files.filter(f => f.endsWith('.desktop'))) try {
      const t = fs.readFileSync(path.join(d, 'applications', f), 'utf8');
      if (!/^NoDisplay=true/m.test(t)) apps.push({ name: (/^Name=(.*)$/m.exec(t) || [])[1] || f, id: f.slice(0, -8) });
    } catch {}
  }
  const a = pick(apps, name); if (!a) return `No app called ${name} was found.`;
  return await exec('gtk-launch', [a.id]) === null ? `Could not open ${a.name}.` : `Opened ${a.name}. Take a screenshot to see it.`;
}
module.exports = { run, openApp, pick };
