'use strict';
const path = require('path'), fs = require('fs'), os = require('os');

const LEVELS = {
  full: { name: 'Full Access', summary: "Never asks. It sends, buys, deletes, runs any command and opens private files on its own. The only stop left is OpenAI's: if it flags something on screen as a trick, you're asked." },
  balanced: { name: 'Balanced', summary: 'Looks around and clicks freely. Asks before changing files or running commands, and is told to ask before sending, buying or deleting. A good place to start.' },
  ask: { name: 'Ask Every Time', summary: 'Asks before every click, keystroke, file change and command. Slow, but you see each step first.' },
  locked: { name: 'Super Secure', summary: 'Asks before everything, even reading a file. Turns off commands, web search, and screen sharing in voice chats.' },
};
const FULL_WARNING = "Freefall will never check with you first: not before sending, buying, deleting, running commands, or opening files that hold passwords and keys. If it misunderstands you, or a web page tricks it, some of that can't be undone.";

/** Absolute, ~ or home-relative. */
function resolvePath(p) {
  p = String(p || '~').trim();
  if (p === '~' || /^~[\\/]/.test(p)) p = path.join(os.homedir(), p.slice(1));
  return path.resolve(os.homedir(), p);
}
/** Where a path really leads, following links in the part of it that exists. */
function realPath(p) {
  let head = p, tail = [];
  for (;;) {
    try { return path.join(fs.realpathSync.native(head), ...tail); } catch {}
    const up = path.dirname(head);
    if (up === head) return p;
    tail.unshift(path.basename(head)); head = up;
  }
}
const SECRET = [
  /\/\.(ssh|aws|gnupg|kube|azure|docker|password-store|mozilla|thunderbird|pki)(\/|$)/,
  /\/\.config\/(gcloud|gh|google-chrome|chromium|bravesoftware|microsoft-edge|1password|bitwarden|op)(\/|$)/,
  /\/\.local\/share\/(keyrings|kwalletd)(\/|$)/, /\/snap\/(firefox|chromium)(\/|$)/, /\/\.var\/app(\/|$)/,
  /\/appdata\/.*\/(chrome|edge|chromium|brave-browser|vivaldi)\/user data(\/|$)/, /\/appdata\/.*\/(mozilla|thunderbird|opera software|1password|bitwarden|signal|discord|slack)(\/|$)/,
  /\/microsoft\/(credentials|protect|vault|crypto|outlook|systemcertificates)(\/|$)/, /\/windows\/system32\/config(\/|$)/,
  /\/etc\/(shadow|gshadow|sudoers)/, /\/proc\//,
  /\/(appdata\/roaming|\.config)\/freefall(\/|$)/,
  /\/(\.env(\..*)?|\.netrc|_netrc|\.npmrc|\.pypirc|\.git-credentials|credentials(\.json)?|id_(rsa|dsa|ecdsa|ed25519)|consolehost_history\.txt|\.bash_history|\.zsh_history|[^/]*\.(pem|p12|pfx|key|kdbx|ppk|rdp))$/,
];
const STARTUP = [
  /\/\.(bashrc|bash_profile|bash_login|bash_logout|profile|zshrc|zshenv|zprofile|zlogin|xprofile|xinitrc|xsessionrc|gitconfig)$/,
  /\/\.config\/(autostart|systemd|environment\.d|fish|plasma-workspace|git)(\/|$)/, /\/\.local\/(bin|share\/(applications|systemd|dbus-1))(\/|$)/,
  /\/start menu\//, /\/(windows)?powershell\/.*profile\.ps1$/,
];
const SYSTEM = [/^[a-z]:\/(windows|program files|program files \(x86\)|programdata)(\/|$)/, /^\/(etc|usr|bin|sbin|lib|lib64|boot|opt|var|root|sys|dev)(\/|$)/];

/** Why touching a path needs a yes, or null. */
function pathRisk(p, writing) {
  const raw = String(p || '');
  // Network paths can leak your Windows password hash; device paths and streams dodge the checks below.
  if (/^[\\/]{2}/.test(raw.trim())) return 'is on another computer or a raw device';
  const full = resolvePath(raw);
  if (process.platform === 'win32' && full.indexOf(':', 2) !== -1) return 'is a hidden part of a file';
  for (const q of new Set([full, realPath(full)])) {
    const n = q.replace(/\\/g, '/').toLowerCase().split('/').map(s => s.replace(/(?<=[^.])[. ]+$/, '')).join('/');
    if (n.startsWith('//')) return 'is on another computer';
    if (SECRET.some(r => r.test(n))) return 'may hold passwords, keys or private messages';
    if (writing && STARTUP.some(r => r.test(n))) return 'can change what runs on this computer by itself';
    if (writing && SYSTEM.some(r => r.test(n))) return 'is part of the system or an installed app';
  }
  return null;
}
/** Text for an approval box: says so when something is too long to show. */
const shown = (s, max = 1500) => (s = String(s ?? ''), s.length <= max ? s : s.slice(0, max) + `\n\n⚠️ ${s.length - max} more characters are not shown.`);

module.exports = { LEVELS, FULL_WARNING, resolvePath, realPath, pathRisk, shown };
