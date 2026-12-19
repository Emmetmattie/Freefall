'use strict';
// Gets the wake word model (Apache-2.0, https://github.com/k2-fsa/sherpa-onnx), and with --voices a test voice, at build time.
const { createHash } = require('crypto'), { execFileSync } = require('child_process'), fs = require('fs'), path = require('path');
const BASE = 'https://github.com/k2-fsa/sherpa-onnx/releases/download/';
const MODEL = 'sherpa-onnx-kws-zipformer-gigaspeech-3.3M-2024-01-01', VOICE = 'vits-piper-en_US-libritts_r-medium-int8';
async function get(url, sha, name) {
  const b = Buffer.from(await (await fetch(url)).arrayBuffer()), got = createHash('sha256').update(b).digest('hex');
  if (got !== sha) throw new Error(`${name}: wrong checksum ${got}`);
  fs.writeFileSync(path.join(__dirname, 'x.tar.bz2'), b);
  execFileSync('tar', ['-xjf', 'x.tar.bz2'], { cwd: __dirname, stdio: 'inherit' }); fs.rmSync(path.join(__dirname, 'x.tar.bz2'));
}
(async () => {
  await get(`${BASE}kws-models/${MODEL}.tar.bz2`, 'f170013b4716e41b62b9bfd809687c207cef798ef9bc6534d524e17af9b6561a', 'model');
  for (const p of ['encoder', 'decoder', 'joiner']) fs.copyFileSync(path.join(__dirname, MODEL, `${p}-epoch-12-avg-2-chunk-16-left-64.int8.onnx`), path.join(__dirname, p + '.onnx'));
  fs.copyFileSync(path.join(__dirname, MODEL, 'tokens.txt'), path.join(__dirname, 'tokens.txt'));
  fs.rmSync(path.join(__dirname, MODEL), { recursive: true });
  if (process.argv.includes('--voices')) { await get(`${BASE}tts-models/${VOICE}.tar.bz2`, '7e4552e239988f4896872822b56e99e0e9e00958164e3f6bdf5ee14391fbe829', 'voice'); fs.rmSync(path.join(__dirname, 'voice'), { recursive: true, force: true }); fs.renameSync(path.join(__dirname, VOICE), path.join(__dirname, 'voice')); }
})().catch(e => { console.error(e); process.exit(1); });
