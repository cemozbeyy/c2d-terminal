// GET /api/windows-stats  with  Authorization: Bearer $WAITLIST_ADMIN_TOKEN
// -> {count, interestCount, latest: [{email, reason, ts}]} (newest 200; ipHash is not returned)
import { config, redis, json, fail, safeEqual, VOTERS, INTEREST } from './_waitlist.mjs';

export async function GET(request) {
  const admin = process.env.WAITLIST_ADMIN_TOKEN;
  const auth = request.headers.get('authorization') || '';
  if (!admin || !auth.startsWith('Bearer ') || !safeEqual(auth.slice(7), admin)) return json({ error: 'Unauthorized' }, 401);
  try {
    const [count, interestCount, raw] = await redis(config(), ['SCARD', VOTERS], ['LLEN', INTEREST], ['LRANGE', INTEREST, '0', '199']);
    const latest = raw.map((s) => {
      try { const e = JSON.parse(s); return { email: e.email || null, reason: e.reason || null, ts: e.ts }; }
      catch { return { email: null, reason: null, ts: null }; }
    });
    return json({ count, interestCount, latest });
  } catch (err) {
    return fail(err, false);
  }
}
