'use strict';
const path = require('path');
/** Finds "Jarvis" in speech, on this computer only. */
class Spotter {
  constructor(dir, { threshold = 0.25, score = 1.5, paths = 4, keywords = path.join(dir, 'keywords.txt') } = {}) {
    const { KeywordSpotter } = require('sherpa-onnx-node'), f = n => path.join(dir, n);
    this.kws = new KeywordSpotter({ featConfig: { sampleRate: 16000, featureDim: 80 }, modelConfig: { transducer: { encoder: f('encoder.onnx'), decoder: f('decoder.onnx'), joiner: f('joiner.onnx') }, tokens: f('tokens.txt'), numThreads: 1, provider: 'cpu', debug: 0 },
      maxActivePaths: paths, numTrailingBlanks: 1, keywordsScore: score, keywordsThreshold: threshold, keywordsFile: keywords });
    this.reset();
  }
  reset() { this.stream = this.kws.createStream(); }
  /** True when the name was just said. */
  feed(samples, sampleRate) {
    this.stream.acceptWaveform({ samples, sampleRate });
    while (this.kws.isReady(this.stream)) { this.kws.decode(this.stream); if (this.kws.getResult(this.stream).keyword) { this.reset(); return true; } }
    return false;
  }
}
module.exports = { Spotter };
