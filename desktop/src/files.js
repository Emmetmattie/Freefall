'use strict';
const fsp = require('fs/promises'), fs = require('fs'), path = require('path');
const { resolvePath, pathRisk, shown } = require('./security');

const NAMES = ['list_files', 'read_file', 'write_file', 'move_file', 'trash_file', 'make_folder', 'search_files'];
const CHANGING = ['write_file', 'move_file', 'trash_file', 'make_folder'];
const MAX_READ = 200_000;

function risk(name, a) {
  const writing = CHANGING.includes(name);
  for (const k of ['path', 'from', 'to']) if (a[k]) { const r = pathRisk(a[k], writing); if (r) return r; }
  return null;
}
function describe(name, a) {
  switch (name) {
    case 'write_file': return `${a.append ? 'Add to' : 'Write'} ${a.path}\n\n${shown(a.content)}`;
    case 'move_file': return `Move ${a.from} to ${a.to}`;
    case 'trash_file': return `Move ${a.path} to the trash`;
    case 'make_folder': return `Make the folder ${a.path}`;
    case 'read_file': return `Read ${a.path} and send its text to the AI`;
    case 'list_files': return `List ${a.path || 'your home folder'}`;
    default: return `Search ${a.path} for “${a.query}”`;
  }
}
/** `trash` moves a path to the system's trash. */
async function run(name, a, trash) {
  try { return await perform(name, a, trash); } catch (e) { return 'Failed: ' + e.message; }
}
async function perform(name, a, trash) {
  const p = resolvePath(a.path);
  switch (name) {
    case 'list_files': {
      let items = await fsp.readdir(p, { withFileTypes: true });
      if (!a.show_hidden) items = items.filter(i => !i.name.startsWith('.'));
      items.sort((x, y) => x.name.localeCompare(y.name, undefined, { numeric: true }));
      if (!items.length) return `${p} is empty.`;
      const lines = await Promise.all(items.slice(0, 300).map(async i => {
        if (i.isDirectory()) return i.name + '/';
        try { const s = await fsp.stat(path.join(p, i.name)); return `${i.name}  (${s.size} bytes, ${s.mtime.toISOString().slice(0, 16).replace('T', ' ')})`; } catch { return i.name; }
      }));
      if (items.length > 300) lines.push(`…and ${items.length - 300} more.`);
      return `${p}:\n${lines.join('\n')}`;
    }
    case 'read_file': {
      const h = await fsp.open(p, 'r');
      try {
        const { size } = await h.stat(), b = Buffer.alloc(Math.min(size, MAX_READ));
        const { bytesRead } = await h.read(b, 0, b.length, 0), d = b.subarray(0, bytesRead);
        if (d.includes(0)) return `${path.basename(p)} is not a text file (${size} bytes). Open it in an app to see it.`;
        return d.toString('utf8') + (size > MAX_READ ? `\n[Only the first ${MAX_READ} bytes of ${size} are shown.]` : '');
      } finally { await h.close(); }
    }
    case 'write_file': {
      const text = String(a.content ?? '');
      await fsp.mkdir(path.dirname(p), { recursive: true });
      if (a.append && fs.existsSync(p)) { await fsp.appendFile(p, text); return `Added ${Buffer.byteLength(text)} bytes to ${p}.`; }
      let note = '';
      if (fs.existsSync(p)) { await trash(p); note = ' The previous version is in the trash.'; }
      await fsp.writeFile(p, text);
      return `Wrote ${Buffer.byteLength(text)} bytes to ${p}.${note}`;
    }
    case 'move_file': {
      const from = resolvePath(a.from); let to = resolvePath(a.to);
      if (fs.existsSync(to) && fs.statSync(to).isDirectory()) to = path.join(to, path.basename(from));
      if (fs.existsSync(to)) return `Failed: ${to} already exists. Trash it first or pick another name.`;
      await fsp.mkdir(path.dirname(to), { recursive: true });
      try { await fsp.rename(from, to); }
      catch (e) {
        if (e.code !== 'EXDEV') throw e;   // another drive: copy, then trash the original
        await fsp.cp(from, to, { recursive: true, errorOnExist: true, force: false }); await trash(from);
      }
      return `Moved to ${to}.`;
    }
    case 'trash_file':
      if (!fs.existsSync(p)) return `Failed: ${p} does not exist.`;
      await trash(p); return `Moved ${p} to the trash.`;
    case 'make_folder': await fsp.mkdir(p, { recursive: true }); return `Made ${p}.`;
    case 'search_files': {
      const q = String(a.query || '').toLowerCase(), hits = [], end = Date.now() + 15_000;
      if (!q) return 'Failed: give a query.';
      const queue = [p]; let cut = false;
      while (queue.length && hits.length < 100) {
        if (Date.now() > end) { cut = true; break; }
        const dir = queue.shift(); let items;
        try { items = await fsp.readdir(dir, { withFileTypes: true }); } catch { continue; }
        for (const i of items) {
          if (i.name.startsWith('.') || i.name === 'node_modules' || i.name === 'AppData') continue;
          const f = path.join(dir, i.name);
          if (i.name.toLowerCase().includes(q)) hits.push(f);
          if (i.isDirectory()) queue.push(f);
        }
      }
      return (hits.length ? hits.join('\n') : `Nothing found for “${a.query}”.`) + (cut ? '\n(Stopped after 15 s; search a smaller folder for more.)' : '');
    }
  }
}
module.exports = { NAMES, CHANGING, risk, describe, run };
