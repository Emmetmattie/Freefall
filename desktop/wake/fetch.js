'use strict';
// Gets the wake word model (Apache-2.0, https://github.com/k2-fsa/sherpa-onnx), and with --voices a test voice, at build time.
const { createHash } = require('crypto'), { execFileSync } = require('child_process'), fs = require('fs'), path = require('path');
const BASE = 'https://github.com/k2-fsa/sherpa-onnx/releases/download/';
const MODEL = 'sherpa-onnx-kws-zipformer-gigaspeech-3.3M-2024-01-01', VOICE = 'vits-vctk';
async function download(url, sha, name) {
  const b = Buffer.from(await (await fetch(url)).arrayBuffer()), got = createHash('sha256').update(b).digest('hex');
  if (got !== sha) throw new Error(`${name}: wrong checksum ${got}`);
  return b;
}
async function get(url, sha, name) {
  const b = await download(url, sha, name);
  fs.writeFileSync(path.join(__dirname, 'x.tar.bz2'), b);
  execFileSync('tar', ['-xjf', 'x.tar.bz2'], { cwd: __dirname, stdio: 'inherit' }); fs.rmSync(path.join(__dirname, 'x.tar.bz2'));
}
(async () => {
  fs.writeFileSync(path.join(__dirname, 'LICENSE-sherpa-onnx.txt'), await download('https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/v2.0.4/LICENSE', 'cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30', 'licence'));
  await get(`${BASE}kws-models/${MODEL}.tar.bz2`, 'f170013b4716e41b62b9bfd809687c207cef798ef9bc6534d524e17af9b6561a', 'model');
  for (const p of ['encoder', 'decoder', 'joiner']) fs.copyFileSync(path.join(__dirname, MODEL, `${p}-epoch-12-avg-2-chunk-16-left-64.int8.onnx`), path.join(__dirname, p + '.onnx'));
  fs.copyFileSync(path.join(__dirname, MODEL, 'tokens.txt'), path.join(__dirname, 'tokens.txt'));
  fs.rmSync(path.join(__dirname, MODEL), { recursive: true });
  if (process.argv.includes('--voices')) { await get(`${BASE}tts-models/${VOICE}.tar.bz2`, '4f0a02db66914b3760b144cebc004e65dd4d1aeef43379f2b058849e74002490', 'voice'); fs.rmSync(path.join(__dirname, 'voice'), { recursive: true, force: true }); fs.renameSync(path.join(__dirname, VOICE), path.join(__dirname, 'voice')); }
})().catch(e => { console.error(e); process.exit(1); });
