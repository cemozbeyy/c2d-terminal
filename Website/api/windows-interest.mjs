// POST /api/windows-interest  (form-encoded: email?, reason?, website = honeypot)
// Stores {want, email?, reason?, ts, ipHash}. Counts as a +1 only when want=yes, so "why not" replies never inflate the count.
import { config, ipHash, redis, json, wantsHtml, back, fail, VOTERS, INTEREST } from './_waitlist.mjs';

const MAX_EMAIL = 254, MAX_REASON = 1000, PER_HOUR = 5;
const EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

export async function POST(request) {
  const html = wantsHtml(request);
  const bad = (msg) => (html ? back('invalid') : json({ error: msg }, 400));
  try {
    const cfg = config();
    let form;
    try { form = await request.formData(); } catch { return bad('Send the form as form data.'); }
    const field = (k) => (typeof form.get(k) === 'string' ? form.get(k).trim() : '');
    const email = field('email'), reason = field('reason'), want = field('want') === 'no' ? 'no' : field('want') === 'yes' ? 'yes' : '';
    if (field('website')) return html ? back('thanks') : json({ ok: true }); // bot filled the hidden field
    if (!email && !reason) return bad('Add an email or a reason, or just press +1.');
    if (email && (email.length > MAX_EMAIL || !EMAIL.test(email))) return bad('That email address does not look right.');
    if (reason.length > MAX_REASON) return bad('Please keep the reason under ' + MAX_REASON + ' characters.');

    const hash = ipHash(request, cfg.salt), rl = 'win:rl:' + hash;
    // Rate limit first, as its own call: window starts on the first post of the hour.
    const [, n] = await redis(cfg, ['SET', rl, '0', 'NX', 'EX', '3600'], ['INCR', rl]);
    if (n > PER_HOUR) return html ? back('slow') : json({ error: 'Too many messages from this network. Try again in an hour.' }, 429);

    const entry = { ts: new Date().toISOString(), ipHash: hash, want: want || 'unsaid' };
    if (email) entry.email = email;
    if (reason) entry.reason = reason;
    const cmds = [['LPUSH', INTEREST, JSON.stringify(entry)]];
    if (want === 'yes') cmds.push(['SADD', VOTERS, hash]);
    cmds.push(['SCARD', VOTERS]);
    const out = await redis(cfg, ...cmds);
    return html ? back('thanks') : json({ ok: true, count: out[out.length - 1], voted: want === 'yes' });
  } catch (err) {
    return fail(err, html);
  }
}
