'use strict';
// Runs apart from the app, so a fault in the listener can't take Freefall down.
const { Spotter } = require('./spotter');
const port = process.parentPort, spotter = new Spotter(process.argv[2]);
port.on('message', ({ data }) => {
  if (data === 'reset') return spotter.reset();
  const b = Buffer.from(data), f = new Float32Array(b.length >> 1);
  for (let i = 0; i < f.length; i++) f[i] = b.readInt16LE(i * 2) / 32768;
  if (spotter.feed(f, 24000)) port.postMessage('wake');
});
port.postMessage('ready');
