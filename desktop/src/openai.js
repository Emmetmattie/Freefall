'use strict';
const BLANK = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';
const MODELS = {
  'gpt-6.1-terra': { name: 'GPT-6.1 Terra (fast, cheapest)', in: 1, cached: 0.05, out: 5 },
  'gpt-6.2-sol': { name: 'GPT-6.2 Sol (smarter, about 2x the price)', in: 2, cached: 0.1, out: 10 },
  'gpt-6.3-astra': { name: 'GPT-6.3 Astra (smartest, about 8x the price)', in: 8, cached: 0.8, out: 40 },
  'gpt-6-luna': { name: 'GPT-6 Luna (quickest, cheapest, less careful)', in: 0.1, cached: 0.01, out: 0.5 },
  'gpt-5.6-sol': { name: 'GPT-5.6 Sol', in: 5, cached: 0.5, out: 30 },
  'gpt-5.6-terra': { name: 'GPT-5.6 Terra', in: 2, cached: 0.2, out: 12 },
  'gpt-5.6-luna': { name: 'GPT-5.6 Luna', in: 0.2, cached: 0.02, out: 1.2 },
};
function cost(model, u) {
  const p = MODELS[model] || MODELS['gpt-6.1-terra'], cached = u?.input_tokens_details?.cached_tokens || 0, wrote = u?.input_tokens_details?.cache_write_tokens || 0;
  return (Math.max(0, (u?.input_tokens || 0) - cached - wrote) * p.in + wrote * p.in * 1.25 + cached * p.cached + (u?.output_tokens || 0) * p.out) / 1e6;
}
class APIError extends Error { constructor(m, status = 0) { super(m); this.status = status; } }
function explain(status, text) {
  let m = text.slice(0, 300); try { m = JSON.parse(text).error?.message || m; } catch {}
  if (status === 401 || status === 403) return 'OpenAI rejected the API key. Check it in Settings.';
  if (/quota|billing|insufficient|credits remaining/i.test(m)) return 'Your OpenAI account is out of credit.';
  return m || `OpenAI answered ${status}.`;
}
/** One streamed request to the Responses API. Resolves to the finished response. */
async function respond({ base, key, body, signal, onText = () => {}, delay = 1000 }) {
  for (let attempt = 0; ; attempt++) {
    const r = await fetch(base + '/responses', { method: 'POST', signal, headers: { Authorization: 'Bearer ' + key, 'Content-Type': 'application/json' }, body: JSON.stringify({ ...body, stream: true }) });
    if (!r.ok) {
      const t = await r.text();
      if ((r.status >= 500 || (r.status === 429 && /rate/i.test(t))) && attempt < 3) { await new Promise(d => setTimeout(d, delay * 2 ** attempt)); signal?.throwIfAborted(); continue; }
      throw new APIError(explain(r.status, t), r.status);
    }
    let buf = '', text = '';
    const dec = new TextDecoder();
    for await (const chunk of r.body) {
      buf += dec.decode(chunk, { stream: true });
      let nl;
      while ((nl = buf.indexOf('\n')) >= 0) {
        const line = buf.slice(0, nl).trim(); buf = buf.slice(nl + 1);
        if (!line.startsWith('data:')) continue;
        let e; try { e = JSON.parse(line.slice(5)); } catch { continue; }
        if (e.type === 'response.output_text.delta') onText(text += e.delta || '');
        else if (e.type === 'response.completed') return e.response;
        else if (e.type === 'response.failed' || e.type === 'response.incomplete') throw new APIError(e.response?.error?.message || e.response?.incomplete_details?.reason || 'The model stopped before finishing.');
        else if (e.type === 'error') throw new APIError(e.message || e.error?.message || 'OpenAI returned an error.');
      }
    }
    throw new APIError('The connection closed early.');
  }
}
async function check({ base, key, model }) {
  const r = await fetch(`${base}/models/${encodeURIComponent(model)}`, { headers: { Authorization: 'Bearer ' + key } });
  if (!r.ok) throw new APIError(explain(r.status, await r.text()), r.status);
}
module.exports = { BLANK, MODELS, cost, respond, check, APIError };
