// GET  /api/windows-vote -> {count, alreadyVoted}
// POST /api/windows-vote -> {count, alreadyVoted}; one vote per salted IP hash.
import { config, ipHash, redis, json, wantsHtml, back, fail, VOTERS } from './_waitlist.mjs';

export async function GET(request) {
  try {
    const cfg = config();
    const [count, member] = await redis(cfg, ['SCARD', VOTERS], ['SISMEMBER', VOTERS, ipHash(request, cfg.salt)]);
    return json({ count, alreadyVoted: member === 1 });
  } catch (err) {
    return fail(err, false);
  }
}

export async function POST(request) {
  const html = wantsHtml(request);
  try {
    const cfg = config();
    const [added, count] = await redis(cfg, ['SADD', VOTERS, ipHash(request, cfg.salt)], ['SCARD', VOTERS]);
    return html ? back('voted') : json({ count, alreadyVoted: added === 0 });
  } catch (err) {
    return fail(err, html);
  }
}
