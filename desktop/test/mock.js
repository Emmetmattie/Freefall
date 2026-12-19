'use strict';
// A stand-in for OpenAI that enforces the API's rules on what it's sent. A request's text is a JSON list of replies to play back.
const http = require('http'), { WebSocketServer } = require('ws');
const KEY = 'test-key';
function problems(b) {
  const bad = [], open = new Map(); let images = 0;
  for (const i of b.input) {
    if (i.type === 'message') { if (open.size) bad.push('message while calls are open'); for (const c of i.content) if (c.type === 'input_image') images++; }
    if (i.type === 'computer_call') { if (!/^cu/.test(i.id)) bad.push('computer call id'); open.set(i.call_id, i.type); }
    if (i.type === 'function_call') open.set(i.call_id, i.type);
    if (/_output$/.test(i.type)) { if (open.get(i.call_id) !== i.type.replace('_output', '')) bad.push('output without a call'); open.delete(i.call_id); }
  }
  if (open.size) bad.push('unanswered call'); if (images > 1) bad.push('multiple image inputs');
  if (b.store !== false || !b.stream) bad.push('store/stream');
  return bad;
}
function start() {
  const requests = [], heard = [], sockets = [], step = new Map();
  const server = http.createServer((q, r) => {
    let d = ''; q.on('data', c => d += c).on('end', () => {
      if (q.headers.authorization !== 'Bearer ' + KEY) { r.writeHead(401, { 'Content-Type': 'application/json' }); return r.end('{"error":{"message":"bad key"}}'); }
      if (q.method === 'GET' && q.url.startsWith('/v1/models/')) return r.end('{}');
      const b = JSON.parse(d), bad = problems(b); requests.push(b);
      if (bad.length) { r.writeHead(400); return r.end(JSON.stringify({ error: { message: 'MOCK: ' + bad.join(', ') } })); }
      const text = b.input.filter(i => i.role === 'user').map(i => i.content[0].text).filter(t => t.startsWith('[[')).at(-1);
      const n = step.get(text) || 0; step.set(text, n + 1);
      const output = JSON.parse(text)[n] || [{ type: 'message', content: [{ type: 'output_text', text: 'Done.' }] }];
      r.writeHead(200, { 'Content-Type': 'text/event-stream' });
      const all = `data: ${JSON.stringify({ type: 'response.output_text.delta', delta: 'Wörk' })}\n\ndata: ${JSON.stringify({ type: 'response.completed', response: { output, usage: { input_tokens: 1000, output_tokens: 100 } } })}\n\n`;
      const buf = Buffer.from(all); r.write(buf.subarray(0, 48)); setTimeout(() => r.end(buf.subarray(48)), 5);   // split mid-event
    });
  });
  const wss = new WebSocketServer({ server, path: '/v1/realtime' });
  wss.on('connection', (ws, q) => {
    if (q.headers.authorization !== 'Bearer ' + KEY) return ws.close();
    sockets.push(ws);
    const say = o => ws.send(JSON.stringify(o)); let spoke = false;
    ws.on('message', m => {
      const e = JSON.parse(m); heard.push(e);
      if (e.type === 'session.update') say({ type: 'session.updated' });
      if (e.type === 'input_audio_buffer.append' && !spoke) {
        spoke = true;
        say({ type: 'input_audio_buffer.speech_started' }); say({ type: 'input_audio_buffer.speech_stopped' }); say({ type: 'input_audio_buffer.committed', item_id: 'u1' });
      }
      if (e.type === 'response.create' && !ws.answered) {
        ws.answered = true; say({ type: 'response.created' });
        const pcm = Buffer.alloc(48000 * 2); for (let i = 0; i < pcm.length / 2; i++) pcm.writeInt16LE(Math.sin(i / 10) * 3000, i * 2);
        say({ type: 'response.output_audio.delta', item_id: 'a1', delta: pcm.toString('base64') });
        say({ type: 'response.output_item.done', item: { type: 'function_call', status: 'completed', name: 'use_computer', call_id: 'f1', arguments: JSON.stringify({ instruction: '[[]]' }) } });
        say({ type: 'response.done', response: { status: 'completed', usage: { input_token_details: { audio_tokens: 1000 }, output_token_details: { audio_tokens: 1000 } } } });
        setTimeout(() => say({ type: 'input_audio_buffer.speech_started' }), 700);   // the user talks over the reply
      }
    });
  });
  return new Promise(done => server.listen(0, '127.0.0.1', () => { const p = server.address().port; done({ server, requests, heard, sockets, api: `http://127.0.0.1:${p}/v1`, ws: `ws://127.0.0.1:${p}/v1/realtime`, close: () => { for (const c of wss.clients) c.terminate(); server.closeAllConnections(); server.close(); } }); }));
}
module.exports = { start, KEY };
