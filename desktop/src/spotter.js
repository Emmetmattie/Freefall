'use strict';
const path = require('path');
/** Finds "Jarvis" in speech, on this computer only. keywords.txt also lists phrases that sound alike, so they are heard as themselves. */
class Spotter {
  constructor(dir, { threshold = 0.1, score = 2, paths = 12, keywords = path.join(dir, 'keywords.txt') } = {}) {
    const { KeywordSpotter } = require('sherpa-onnx-node'), f = n => path.join(dir, n);
    this.kws = new KeywordSpotter({ featConfig: { sampleRate: 16000, featureDim: 80 }, modelConfig: { transducer: { encoder: f('encoder.onnx'), decoder: f('decoder.onnx'), joiner: f('joiner.onnx') }, tokens: f('tokens.txt'), numThreads: 1, provider: 'cpu', debug: 0 },
      maxActivePaths: paths, numTrailingBlanks: 1, keywordsScore: score, keywordsThreshold: threshold, keywordsFile: keywords });
    this.reset();
  }
  reset() { this.stream = this.kws.createStream(); }
  /** True when the name was just said. */
  feed(samples, sampleRate) {
    this.stream.acceptWaveform({ samples, sampleRate });
    while (this.kws.isReady(this.stream)) { this.kws.decode(this.stream); const k = this.kws.getResult(this.stream).keyword; if (k) { this.kws.reset(this.stream); if (k === 'JARVIS') { this.reset(); return true; } } }
    return false;
  }
}
module.exports = { Spotter };
