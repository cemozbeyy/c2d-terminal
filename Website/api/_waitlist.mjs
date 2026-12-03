// Shared helpers for the Windows waitlist functions. Files starting with "_" are not routes.
// Storage: Upstash Redis over its REST API (env names injected by Vercel's Upstash integration).
// Commands always go in the POST body, never the URL, so emails never land in request logs.
import { createHash, timingSafeEqual } from 'node:crypto';

export const VOTERS = 'win:voters';     // set of salted IP hashes
export const INTEREST = 'win:interest'; // list of JSON entries, newest first

export class Unavailable extends Error {}

export function config() {
  const url = process.env.KV_REST_API_URL, token = process.env.KV_REST_API_TOKEN, salt = process.env.WAITLIST_SALT;
  if (!url || !token || !salt) throw new Unavailable('Windows waitlist storage is not configured yet.');
  return { url: url.replace(/\/+$/, ''), token, salt };
}

// Vercel sets x-forwarded-for itself (client values are overwritten), first entry is the client.
export function clientIp(request) {
  const xff = request.headers.get('x-forwarded-for');
  return (xff && xff.split(',')[0].trim()) || request.headers.get('x-real-ip') || 'unknown';
}

export function ipHash(request, salt) {
  return createHash('sha256').update(clientIp(request) + salt).digest('hex');
}

// Runs commands as one pipeline; any per-command error fails the whole call.
export async function redis(cfg, ...commands) {
  const res = await fetch(cfg.url + '/pipeline', {
    method: 'POST',
    headers: { Authorization: 'Bearer ' + cfg.token, 'Content-Type': 'application/json' },
    body: JSON.stringify(commands),
  });
  if (!res.ok) throw new Error('storage HTTP ' + res.status);
  const out = await res.json();
  if (!Array.isArray(out) || out.some((r) => !r || r.error !== undefined)) throw new Error('storage command failed');
  return out.map((r) => r.result);
}

export function json(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store' },
  });
}

// A plain <form> post (no JS) asks for text/html; answer with a tiny readable page, not raw JSON.
export function wantsHtml(request) {
  return !(request.headers.get('accept') || '').includes('application/json');
}

const MESSAGES = {
  voted: 'Thanks! Your +1 for C2D Terminal on Windows is counted.',
  thanks: 'Thanks! We got your note about C2D Terminal on Windows.',
  invalid: 'Please add a valid email or a reason (up to 1000 characters).',
  slow: 'Too many messages from this network. Please try again in an hour.',
  unavailable: 'The Windows waitlist is not open yet. You can vote on GitHub instead.',
  error: 'Something went wrong. Please try again later.',
};
const STATUS = { voted: 200, thanks: 200, invalid: 400, slow: 429, unavailable: 503, error: 500 };

export function back(state) {
  const body = '<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">' +
    '<title>C2D Terminal for Windows</title><body style="font:17px/1.5 system-ui,sans-serif;background:#fbf6ee;color:#2d2723;max-width:560px;margin:80px auto;padding:0 20px">' +
    '<p>' + MESSAGES[state] + '</p><p><a href="/#windows" style="color:#5d49e0">Back to C2D Terminal</a>' +
    (state === 'unavailable' ? ' · <a href="https://github.com/cemozbeyy/c2d-terminal/issues/18" style="color:#5d49e0">Vote on GitHub</a>' : '') + '</p>';
  return new Response(body, { status: STATUS[state], headers: { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store' } });
}

// Maps thrown errors to responses. Never logs request data (emails, reasons).
export function fail(err, html) {
  if (err instanceof Unavailable) return html ? back('unavailable') : json({ error: err.message }, 503);
  console.error('windows waitlist: ' + (err && err.message));
  return html ? back('error') : json({ error: 'Something went wrong. Please try again later.' }, 500);
}

export function safeEqual(a, b) {
  const h = (s) => createHash('sha256').update(String(s)).digest();
  return timingSafeEqual(h(a), h(b));
}
