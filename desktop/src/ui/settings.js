'use strict';
const $ = id => document.getElementById(id), F = window.freefall;
let seen = false, onboarded = false;
const fill = (id, o) => $(id).replaceChildren(...o.map(([v, t]) => new Option(t, v)));
async function load() {
  const s = await F.ask('settings');
  $('welcome').hidden = s.onboarded; $('done').hidden = s.onboarded && s.hasKey; $('wayland').hidden = !s.wayland; $('insecure').hidden = s.secure;
  $('key').placeholder = s.hasKey ? 'Saved ✓' : 'Paste your key'; $('removekey').hidden = !s.hasKey;
  $('levels').replaceChildren(...Object.entries(s.levels).map(([id, l]) => {
    const b = document.createElement('button'), n = document.createElement('strong'), d = document.createElement('span');
    b.setAttribute('role', 'radio'); b.setAttribute('aria-checked', s.level === id); n.textContent = l.name; d.textContent = l.summary; b.append(n, d);
    b.onclick = async () => { await F.ask('set', 'level', id); load(); }; return b;
  }));
  fill('model', Object.entries(s.models).map(([k, m]) => [k, m.name])); fill('voiceModel', Object.entries(s.voiceModels).map(([k, m]) => [k, m.name])); fill('voice', s.voices.map(v => [v, v[0].toUpperCase() + v.slice(1)]));
  for (const k of ['model', 'effort', 'pauseEvery', 'voice', 'voiceModel']) $(k).value = String(s[k]);
  for (const k of ['webSearch', 'watchScreen', 'wiggle', 'buddy']) $(k).checked = s[k];
  if (s.onboarded) $('wake').checked = s.wake; else if (!seen) $('wake').checked = true;   // a suggestion until they press Start
  seen = true; onboarded = s.onboarded; $('wakeproblem').hidden = !s.wakeProblem; $('wakeproblem').textContent = s.wakeProblem; $('wigglerow').hidden = s.wayland;
  $('loginrow').hidden = s.loginItem === null; $('loginItem').checked = !!s.loginItem;
  if (document.activeElement !== $('custom')) $('custom').value = s.custom;
  $('nofacts').hidden = s.facts.length > 0;
  $('facts').replaceChildren(...s.facts.map(f => { const li = document.createElement('li'), b = document.createElement('button'); li.textContent = f; b.textContent = 'Forget'; b.onclick = async () => { await F.ask('forget', f); load(); }; li.append(b); return li; }));
}
for (const k of ['model', 'effort', 'voice', 'voiceModel']) $(k).onchange = () => F.ask('set', k, $(k).value);
$('pauseEvery').onchange = () => F.ask('set', 'pauseEvery', Number($('pauseEvery').value));
$('wake').onchange = () => { if (onboarded) F.ask('set', 'wake', $('wake').checked); };
for (const k of ['webSearch', 'watchScreen', 'wiggle', 'buddy', 'loginItem']) $(k).onchange = () => F.ask('set', k, $(k).checked);
$('custom').oninput = () => F.ask('set', 'custom', $('custom').value.slice(0, 4000));
$('keyform').onsubmit = async e => {
  e.preventDefault(); const k = $('key').value.trim(); if (!k) return;
  $('keystatus').className = ''; $('keystatus').textContent = 'Checking…';
  const bad = await F.ask('saveKey', k); $('key').value = '';
  $('keystatus').textContent = bad || 'Works.'; $('keystatus').className = bad ? 'bad' : 'good'; load();
};
$('removekey').onclick = async () => { await F.ask('removeKey'); $('keystatus').textContent = ''; load(); };
$('getkey').onclick = e => { e.preventDefault(); F.tell('link', 'keys'); };
$('done').onclick = () => F.tell('done', $('wake').checked);
window.onfocus = load; load();
