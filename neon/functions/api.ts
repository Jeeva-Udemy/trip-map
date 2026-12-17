/**
 * Tour Guide backend on Neon Functions (replaces the Google Apps Script + Google Sheet backend).
 *
 * It answers exactly the same requests the app already sends to Apps Script:
 *   GET  /?action=places | names | near | fees | seasonal | cache | media
 *   POST /   body: {"action": "...", "token": "<Google access token>", ...}
 * plus a TomTom proxy so the TomTom key stays on the server:
 *   GET  /tt/<tomtom path>?<query>
 * and the Google map for admins only (Map Tiles API; the key stays on the server too):
 *   GET  /gm/check | /gm/view | /gm/tile/<kind>/<z>/<x>/<y>      and  /gm-check (setup test in a browser)
 *   GET  /gm/suggest | /gm/place | /gm/photo | /gm/routes        (Places API (New) and Routes API, shown only, never stored)
 *
 * Secrets come from the environment (never from the app):
 *   DATABASE_URL          injected by Neon
 *   AWS_*                 injected by Neon when the "media" bucket exists (photos & videos)
 *   ADMIN_EMAILS          admin Gmail addresses, comma separated
 *   GOOGLE_CLIENT_IDS     your OAuth client IDs (web, Android, iOS), comma separated
 *   TOMTOM_KEY            optional, TomTom API key used by the proxy
 *   GOOGLE_MAPS_KEY       optional, Google Maps Platform key (admins' Google map): Map Tiles API, Places API (New), Routes API
 *   GOOGLE_TILES_PER_DAY  optional, the most Google map pictures loaded in 24 hours (default 3000)
 *   ALLOWED_ORIGINS       required, e.g. https://jeeva-udemy.github.io (web app origins; other web sites are refused)
 *   APP_SECRET            required, a long random string: signs app passes and video tickets
 *   RAZORPAY_WEBHOOK_SECRET optional, the secret of the Razorpay webhook (event order.paid → <BACKEND_URL>/rzp-webhook)
 *   RAZORPAY_KEY_ID / RAZORPAY_KEY_SECRET   optional, trip video subscriptions (Razorpay Standard Checkout; rzp_test_… keys = test mode)
 *   VIDEO_PRICE_INR / VIDEO_DAYS            optional, subscription price (₹, default 99) and length (default 30 days)
 */
import { Hono } from 'hono';
import { cors } from 'hono/cors';
import { attachDatabasePool } from '@neon/functions';
import { Pool } from 'pg';
import { createHmac, randomUUID, timingSafeEqual } from 'node:crypto';
import { DeleteObjectCommand, GetObjectCommand, HeadObjectCommand, PutObjectCommand, S3Client } from '@aws-sdk/client-s3';
import { getSignedUrl } from '@aws-sdk/s3-request-presigner';

// ---------------------------------------------------------------- setup
const pool = new Pool({ connectionString: process.env.DATABASE_URL, max: 5 });
attachDatabasePool(pool);
const q = (sql: string, params: unknown[] = []) => pool.query(sql, params);

const BUCKET = process.env.MEDIA_BUCKET || 'media';
let s3: S3Client | null = null;
function storage(): S3Client {
  if (!process.env.AWS_ACCESS_KEY_ID || !process.env.AWS_ENDPOINT_URL_S3) throw 'Photo storage is not set up yet.';
  s3 ??= new S3Client({
    region: process.env.AWS_REGION,
    endpoint: process.env.AWS_ENDPOINT_URL_S3,
    credentials: { accessKeyId: process.env.AWS_ACCESS_KEY_ID!, secretAccessKey: process.env.AWS_SECRET_ACCESS_KEY! },
    forcePathStyle: true,
    requestChecksumCalculation: 'WHEN_REQUIRED',
  });
  return s3;
}

const list = (v: string | undefined) => String(v || '').toLowerCase().split(/[\s,;]+/).filter(Boolean);
const ADMINS = () => list(process.env.ADMIN_EMAILS);
const CLIENT_IDS = () => String(process.env.GOOGLE_CLIENT_IDS || '').split(/[\s,;]+/).filter(Boolean);

const SEASONS = ['summer', 'monsoon', 'autumn', 'winter'], TODS = ['morning', 'day', 'evening', 'night'];
const SRC = new Set(['osm', 'tt', 'wiki', 'admin', 'search']);
const MAX_FILE_BYTES = 30 * 1024 * 1024, MAX_FILES = 10;

const str = (v: unknown, n = 500) => String(v == null ? '' : v).slice(0, n);
const num = (v: unknown) => { const n = parseFloat(String(v).replace(',', '.')); return Number.isFinite(n) ? n : NaN; };
const pick = (v: unknown, ok: string[]) =>
  String(v || '').toLowerCase().split(/[\s,;]+/).filter((x, i, a) => ok.includes(x) && a.indexOf(x) === i).join(',');
const newId = (p: string) => p + randomUUID(); // unguessable ids (no time + Math.random)
function hav(a: number, b: number, c: number, d: number) {
  const p = Math.PI / 180, x = Math.sin((c - a) * p / 2), y = Math.sin((d - b) * p / 2);
  return 12742 * Math.asin(Math.sqrt(x * x + Math.cos(a * p) * Math.cos(c * p) * y * y));
}
const r2 = (x: number) => Math.round(x * 100) / 100, r4 = (x: number) => Math.round(x * 1e4) / 1e4;

/** snake_case row → the camelCase objects the app expects (same field names as the old sheet). */
function camel(row: Record<string, unknown>) {
  const o: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(row)) o[k.replace(/_([a-z])/g, (_, c) => c.toUpperCase())] = v;
  return o;
}

// small in-memory caches (each function instance), cleared when data changes
const cache = new Map<string, { t: number; v: unknown }>();
function cached<T>(k: string, ms: number, f: () => Promise<T>): Promise<T> {
  const hit = cache.get(k);
  if (hit && Date.now() - hit.t < ms) return Promise.resolve(hit.v as T);
  return f().then((v) => { cache.set(k, { t: Date.now(), v }); return v; });
}
const dbChanged = () => { cache.delete('names'); cache.delete('info'); cache.delete('places'); };

// ---------------------------------------------------------------- Google sign-in check
type User = { email: string; admin: boolean };
const tokCache = new Map<string, { u: User; exp: number }>();
async function who(token: unknown): Promise<User> {
  const t = str(token, 4000);
  if (!t) throw 'Please sign in with Google.';
  const hit = tokCache.get(t);
  if (hit && hit.exp > Date.now()) return hit.u;
  const r = await fetch('https://oauth2.googleapis.com/tokeninfo?access_token=' + encodeURIComponent(t));
  if (r.status !== 200) throw 'Your sign-in has expired. Please try again.';
  const info = (await r.json()) as Record<string, string>;
  const ids = CLIENT_IDS();
  if (ids.length && !ids.includes(info.aud) && !ids.includes(info.azp)) throw 'This sign-in is not for the Tour Guide app.';
  if (!info.email || String(info.email_verified) !== 'true') throw 'Your Google account email is not verified.';
  const email = info.email.toLowerCase();
  const u = { email, admin: ADMINS().includes(email) };
  const left = Math.min(+info.expires_in || 300, 600) * 1000;
  tokCache.set(t, { u, exp: Date.now() + left });
  if (tokCache.size > 2000) tokCache.clear();
  return u;
}
const needAdmin = (u: User) => { if (!u.admin) throw 'Admins only.'; };

// ---------------------------------------------------------------- signed tokens (app passes, video tickets)
// "<payload>.<HMAC-SHA256 of payload>", payload = base64url of fields joined by "|". Signed with APP_SECRET.
function secret() {
  const s = process.env.APP_SECRET || '';
  if (s.length < 16) throw 'The server is not set up yet (APP_SECRET).';
  return s;
}
const mac = (p: string) => createHmac('sha256', secret()).update(p).digest('base64url');
function seal(fields: (string | number)[]) {
  const p = Buffer.from(fields.join('|')).toString('base64url');
  return p + '.' + mac(p);
}
function unseal(tok: unknown, kind: string): string[] | null {
  const [p, sig] = str(tok, 600).split('.');
  if (!p || !sig) return null;
  const want = Buffer.from(mac(p)), got = Buffer.from(sig);
  if (want.length !== got.length || !timingSafeEqual(want, got)) return null;
  const f = Buffer.from(p, 'base64url').toString().split('|');
  if (f[0] !== kind || !(+f[2] > Date.now())) return null; // [kind, subject, expires(ms), ...]
  return f;
}
const PASS_MS = 12 * 3600 * 1000;
/** A short-lived app pass: needed by the TomTom proxy and for private photos (subject u:<email> or a:<random>). */
const makePass = (subject: string) => { const exp = Date.now() + PASS_MS; return { pass: seal(['pass', subject, exp]), exp }; };
const passWho = (tok: unknown) => unseal(tok, 'pass')?.[1] || '';

// ---------------------------------------------------------------- media (Neon Object Storage)
// Media items keep the old shape {id, type}; ids starting with "n:" live in Neon storage,
// older ids are Google Drive files and keep working.
async function putFile(prefix: string, f: { name?: unknown; type?: unknown; data?: unknown }, onlyImages = false) {
  const type = str(f.type, 80);
  if (!/^(image|video)\//.test(type) || (onlyImages && !type.startsWith('image/'))) {
    throw onlyImages ? 'Screenshots must be pictures.' : 'Only photos and videos are allowed.';
  }
  const bytes = Buffer.from(String(f.data || ''), 'base64');
  if (!bytes.length) throw 'The file is empty.';
  if (bytes.length > (onlyImages ? 8 * 1024 * 1024 : MAX_FILE_BYTES)) throw 'File too large.';
  const safe = str(f.name, 60).replace(/[^\w.-]+/g, '_') || 'file';
  const key = `${prefix}/${randomUUID()}-${safe}`;
  await storage().send(new PutObjectCommand({ Bucket: BUCKET, Key: key, Body: bytes, ContentType: type }));
  return { id: 'n:' + key, type: type.startsWith('video') ? 'video' : 'image' };
}
async function dropFiles(media: unknown) {
  for (const m of Array.isArray(media) ? media : []) {
    const id = String((m as { id?: string }).id || '');
    if (!id.startsWith('n:')) continue;
    try { await storage().send(new DeleteObjectCommand({ Bucket: BUCKET, Key: id.slice(2) })); } catch { /* already gone */ }
  }
}

// ---------------------------------------------------------------- read-only data
async function names() {
  return cached('names', 6 * 3600e3, async () => {
    const out: unknown[][] = [];
    const seen = new Set<string>();
    const reg = new Map<string, [number, number, number]>();
    const { rows } = await q(`select name, lat, lng, coalesce(region,'') region, coalesce(state,'') state
      from place_db where coalesce(active,true) and name <> '' and lat is not null and lng is not null`);
    for (const r of rows) {
      const k = (+r.lat).toFixed(4) + ',' + (+r.lng).toFixed(4);
      if (seen.has(k)) continue;
      seen.add(k);
      out.push([String(r.name).trim(), r4(+r.lat), r4(+r.lng), r.region.trim(), r.state.trim()]);
      if (r.region.trim()) {
        const g = reg.get(r.region.trim() + '|' + r.state.trim()) || [0, 0, 0];
        g[0] += +r.lat; g[1] += +r.lng; g[2]++;
        reg.set(r.region.trim() + '|' + r.state.trim(), g);
      }
    }
    for (const [k, g] of reg) { const p = k.split('|'); out.push([p[0], r4(g[0] / g[2]), r4(g[1] / g[2]), '', p[1], 1]); }
    const pl = await q(`select name, lat, lng from places where coalesce(active,true) and lat is not null and lng is not null`);
    for (const p of pl.rows) out.push([String(p.name), +p.lat, +p.lng, '', '', 2]);
    return { ok: true, names: out.slice(0, 8000) };
  });
}

/** Places within r metres, plus any whose name or region matches what was searched (within 100 km). */
async function near(lat: number, lng: number, r: number, qs0: string) {
  if (!Number.isFinite(lat) || !Number.isFinite(lng)) return { ok: false, error: 'Bad location.' };
  const km = r / 1000;
  const qq = qs0.trim().toLowerCase();
  const qs = qq.length >= 3 ? qq.split(/[\s,]+/).filter((w) => w.length >= 3) : [];
  const span = Math.max(km, qs.length ? 100 : 0);
  const dLat = span / 111, dLng = span / (111 * Math.max(0.2, Math.cos(lat * Math.PI / 180)));
  const { rows } = await q(`select name, coalesce(category,'') category, lat, lng, coalesce(source,'') source, coalesce(region,'') region
      from place_db where coalesce(active,true) and lat between $1 and $2 and lng between $3 and $4`,
    [lat - dLat, lat + dLat, lng - dLng, lng + dLng]);
  const out = [];
  for (const p of rows) {
    const d = hav(lat, lng, +p.lat, +p.lng), txt = (p.name + ' ' + p.region).toLowerCase();
    if (d <= km || (d <= 100 && qs.length && qs.some((w) => txt.includes(w)))) {
      out.push({ n: String(p.name).trim(), t: p.category, a: +p.lat, o: +p.lng, s: p.source, d: r2(d) });
    }
  }
  out.sort((x, y) => x.d - y.d);
  return { ok: true, places: out.slice(0, 80), total: out.length };
}

/** [name, lat, lng, fee, season, tod, tip, category] for fees / best times approved by the admin. */
async function infoAll(): Promise<string[][]> {
  return cached('info', 600e3, async () => {
    const f = await q(`select name, lat, lng, coalesce(fee,'') fee, coalesce(season,'') season, coalesce(tod,'') tod, coalesce(tip,'') tip
      from fees where name <> '' and lat is not null and lng is not null
      and (trim(coalesce(fee,'')) <> '' or coalesce(season,'') <> '' or coalesce(tod,'') <> '')`);
    const p = await q(`select name, lat, lng, coalesce(fee,'') fee, coalesce(season,'') season, coalesce(tod,'') tod, coalesce(tip,'') tip, coalesce(category,'') category
      from places where coalesce(active,true) and (trim(coalesce(fee,'')) <> '' or coalesce(season,'') <> '' or coalesce(tod,'') <> '')`);
    return [
      ...f.rows.map((x) => [x.name, +x.lat, +x.lng, x.fee, x.season, x.tod, x.tip]),
      ...p.rows.map((x) => [x.name, +x.lat, +x.lng, x.fee, x.season, x.tod, x.tip, x.category]),
    ] as unknown as string[][];
  });
}
const infoObj = (x: unknown[]) => ({ n: x[0], a: x[1], o: x[2], f: x[3], s: x[4], t: x[5], p: x[6], c: x[7] || '' });

async function communityPlaces() {
  return cached('places', 300e3, async () => {
    const { rows } = await q(`select id, name, category, description, lat, lng, media, approved_at, fee, ownership, season, tod, tip
      from places where coalesce(active,true) order by approved_at nulls first`);
    return { ok: true, places: rows.map(camel), t: Date.now() };
  });
}

// ---------------------------------------------------------------- writes
async function addPlaces(u: User, input: unknown) {
  if (!Array.isArray(input) || !input.length) return 0;
  const clean = input.slice(0, 100)
    .map((p: Record<string, unknown>) => ({ n: str(p.n, 120).trim(), t: str(p.t, 40), a: +String(p.a), o: +String(p.o), s: SRC.has(String(p.s)) ? String(p.s) : 'search' }))
    .filter((p) => p.n && Math.abs(p.a) <= 90 && Math.abs(p.o) <= 180);
  if (!clean.length) return 0;
  const pad = 0.02;
  const box = await q(`select lower(name) n, lat, lng from place_db where lat between $1 and $2 and lng between $3 and $4`, [
    Math.min(...clean.map((p) => p.a)) - pad, Math.max(...clean.map((p) => p.a)) + pad,
    Math.min(...clean.map((p) => p.o)) - pad, Math.max(...clean.map((p) => p.o)) + pad]);
  const have: [string, number, number][] = box.rows.map((r) => [r.n, +r.lat, +r.lng]);
  let added = 0;
  for (const p of clean) {
    const ln = p.n.toLowerCase();
    if (have.some((h) => { const d = hav(p.a, p.o, h[1], h[2]); return d < 0.04 || (h[0] === ln && d < 1); })) continue;
    if (u.admin) { // an admin's places go straight in
      await q(`insert into place_db (id, name, category, lat, lng, source, added_by, added, active)
        values ($1,$2,$3,$4,$5,$6,$7,current_date,true) on conflict do nothing`, [newId('D'), p.n, p.t, p.a, p.o, p.s, u.email]);
      have.push([ln, p.a, p.o]);
      added++;
      continue;
    }
    // everyone else's wait as candidates until 3 different people sent the same place, or an admin approves
    const key = feeKey(p.n, p.a, p.o);
    await q(`insert into place_candidates (key, email, name, category, lat, lng, source) values ($1,$2,$3,$4,$5,$6,$7)
      on conflict (key, email) do nothing`, [key, u.email, p.n, p.t, p.a, p.o, p.s]);
    if (+(await q('select count(*) c from place_candidates where key=$1', [key])).rows[0].c >= 3 && await promote(key, 'auto')) {
      have.push([ln, p.a, p.o]);
      added++;
    }
  }
  if (added) dbChanged();
  return added;
}

/** Moves a candidate into the place database (atomically: the candidate rows are deleted in the same statement). */
async function promote(key: string, by: string) {
  const r = await q(`with c as (delete from place_candidates where key=$1 returning name, category, lat, lng, source, email, created),
      one as (select * from c order by created limit 1)
    insert into place_db (id, name, category, lat, lng, source, added_by, added, active)
    select $2, name, category, (select avg(lat) from c), (select avg(lng) from c), source, $3, current_date, true from one
    on conflict do nothing returning id`, [key, newId('D'), by === 'auto' ? 'auto (3 users)' : by]);
  return !!r.rowCount;
}

const feeKey = (n: string, lat: number, lng: number) => String(n).toLowerCase().trim() + '@' + (+lat).toFixed(3) + ',' + (+lng).toFixed(3);
async function upsertInfo(db: { query: Pool['query'] }, n: string, lat: number, lng: number, set: Record<string, string>, by: string, admin: string) {
  const cols = Object.keys(set);
  const params: unknown[] = [feeKey(n, lat, lng), n, lat, lng, by, admin, ...cols.map((c) => set[c])];
  await db.query(
    `insert into fees (key, name, lat, lng, reported_by, approved_by, updated${cols.map((c) => ', ' + c).join('')})
     values ($1,$2,$3,$4,$5,$6,now()${cols.map((_, i) => `, $${7 + i}`).join('')})
     on conflict (key) do update set name=excluded.name, lat=excluded.lat, lng=excluded.lng, reported_by=excluded.reported_by,
       approved_by=excluded.approved_by, updated=now()${cols.map((c) => `, ${c}=excluded.${c}`).join('')}`, params);
}


// ---------------------------------------------------------------- trip video: 1 free video, subscriptions, admin-given free access
// Payments use Razorpay Standard Checkout (UPI / cards / net banking), as in
// https://razorpay.com/docs/payments/payment-gateway/web-integration/standard/integration-steps/ :
//   1. videoPay creates an Order on the server and gives the app a signed link to GET /pay/<token>
//   2. that page opens Checkout (checkout.js) for the order
//   3. Checkout's handler posts razorpay_payment_id / razorpay_signature to POST /pay/verify
//   4. the server checks HMAC_SHA256(order_id + "|" + payment_id, KEY_SECRET) with the order_id it stored, then
//      extends the subscription. The order.paid webhook and settlePayments() are back-ups if the page is closed early.
// Older Payment Links (plink_…) rows are still settled. Set in GitHub:
//   Secrets:   RAZORPAY_KEY_ID, RAZORPAY_KEY_SECRET   (Razorpay Dashboard → Account & Settings → API keys)
//   Variables: VIDEO_PRICE_INR (default 99), VIDEO_DAYS (default 30)
const PRICE = () => Math.max(1, Math.round(num(process.env.VIDEO_PRICE_INR)) || 99);
const DAYS = () => Math.max(1, Math.round(num(process.env.VIDEO_DAYS)) || 30);
const payOn = () => !!(process.env.RAZORPAY_KEY_ID && process.env.RAZORPAY_KEY_SECRET);
async function rzp(path: string, body?: unknown) {
  if (!payOn()) throw 'Payments are not set up yet. Please try again later.';
  const auth = Buffer.from(`${process.env.RAZORPAY_KEY_ID}:${process.env.RAZORPAY_KEY_SECRET}`).toString('base64');
  const r = await fetch('https://api.razorpay.com/v1/' + path, {
    method: body ? 'POST' : 'GET',
    headers: { Authorization: 'Basic ' + auth, 'Content-Type': 'application/json' },
    body: body ? JSON.stringify(body) : undefined,
  });
  const j = (await r.json().catch(() => ({}))) as Record<string, any>;
  if (!r.ok) throw j?.error?.description || 'The payment service did not answer. Please try again.';
  return j;
}

/** A payment link was paid: extend that person's subscription (only once per link, even when the webhook and a check race). */
async function markPaid(linkId: string, paymentId: string) {
  const c = await pool.connect();
  try {
    await c.query('begin');
    const p = (await c.query(`update video_payments set status='paid', paid_at=now(), payment_id=$2 where id=$1 and status='created'
      returning email, days`, [linkId, paymentId])).rows[0];
    if (p) {
      await c.query(`insert into video_access (email, paid_until, updated) values ($1, now() + make_interval(days => $2), now())
        on conflict (email) do update set paid_until = greatest(coalesce(video_access.paid_until, now()), now()) + make_interval(days => $2),
        updated = now()`, [p.email, +p.days]);
    }
    await c.query('commit');
    return !!p;
  } catch (e) {
    await c.query('rollback').catch(() => {});
    throw e;
  } finally {
    c.release();
  }
}

const webhookOn = () => !!process.env.RAZORPAY_WEBHOOK_SECRET;
const lastPoll = new Map<string, number>();
/** Fallback when a webhook is missed: asks Razorpay about the user's unpaid links (at most every 2 minutes per user;
 * with the webhook set up, only links older than 3 minutes, which the webhook should have settled already). */
async function settlePayments(email: string) {
  if (!payOn()) return;
  if (Date.now() - (lastPoll.get(email) || 0) < 120000) return;
  lastPoll.set(email, Date.now());
  if (lastPoll.size > 5000) lastPoll.clear();
  const { rows } = await q(`select id from video_payments where email=$1 and status='created'
    and created > now() - interval '7 days' and created < now() - make_interval(mins => $2) order by created limit 5`, [email, webhookOn() ? 3 : 0]);
  for (const p of rows) {
    if (String(p.id).startsWith('order_')) { await settleOrder(p.id); continue; }
    let j: Record<string, any>;
    try { j = await rzp('payment_links/' + encodeURIComponent(p.id)); } catch { continue; }
    const st = String(j.status || '');
    if (st === 'paid') {
      await markPaid(p.id, Array.isArray(j.payments) && j.payments.length ? String(j.payments[0].payment_id || '') : '');
    } else if (st === 'expired' || st === 'cancelled') {
      await q(`update video_payments set status=$2 where id=$1`, [p.id, st]);
    }
  }
}

/** Asks Razorpay whether an order was paid (captured) and, if so, extends the subscription. */
async function settleOrder(orderId: string) {
  let o: Record<string, any>;
  try { o = await rzp('orders/' + encodeURIComponent(orderId)); } catch { return false; }
  if (o.status !== 'paid') return false;
  let pay = '';
  try {
    const ps = await rzp('orders/' + encodeURIComponent(orderId) + '/payments');
    const it = (Array.isArray(ps.items) ? ps.items : []).find((x: any) => x.status === 'captured');
    pay = str(it?.id, 60);
  } catch { /* the order says paid: that is enough */ }
  return markPaid(orderId, pay);
}

/** Signed link to the checkout page of one order (2 hours). */
const payToken = (email: string, orderId: string) => seal(['rzp', email, Date.now() + 2 * 3600 * 1000, orderId]);

/** Counts one video in a single statement, so two videos started at the same time can't both use the free one.
 * Returns why it was allowed (comp | paid | free), or '' when it isn't. */
async function countVideo(u: User): Promise<string> {
  const r = (await q(`insert into video_access (email, free_used_at, videos, updated) values ($1, case when $2 then null else now() end, 1, now())
    on conflict (email) do update set videos = video_access.videos + 1, updated = now(),
      free_used_at = case when video_access.comp or $2 or video_access.paid_until > now() then video_access.free_used_at else now() end
    where video_access.comp or $2 or video_access.paid_until > now() or video_access.free_used_at is null
    returning case when comp or $2 then 'comp' when paid_until > now() then 'paid' else 'free' end as kind`, [u.email, u.admin])).rows[0];
  return r?.kind || '';
}

async function videoStatus(u: User) {
  await settlePayments(u.email);
  const r = (await q('select free_used_at, paid_until, comp, videos from video_access where email=$1', [u.email])).rows[0];
  const paidUntil = r?.paid_until ? new Date(r.paid_until).getTime() : 0;
  const paid = paidUntil > Date.now(), comp = !!r?.comp || u.admin, free = !r?.free_used_at;
  return {
    ok: true,
    // why this user may make a video now: admin/comp > subscription > the 1 free video
    kind: comp ? 'comp' : paid ? 'paid' : free ? 'free' : 'none',
    paidUntil: paidUntil || null,
    videos: r?.videos || 0,
    price: PRICE(),
    days: DAYS(),
    payOn: payOn(),
  };
}

// ---------------------------------------------------------------- search picks ("learn from users")
const pickQ = (s: unknown) => str(s, 80).toLowerCase().replace(/[^\p{L}\p{N}]+/gu, ' ').trim();

/** Places other people picked for these words, near the searcher (within ~150 km), most picked first.
 *  A pick shows for everyone once 2 different people chose it. */
async function picks(q0: string, lat: number, lng: number) {
  const qq = pickQ(q0);
  if (qq.length < 3) return { ok: true, picks: [] };
  const near = Number.isFinite(lat) && Number.isFinite(lng);
  const { rows } = await q(`select name, label, lat, lng, n from search_picks
      where (q = $1 or q like $1 || ' %') and n >= 2
        ${near ? 'and abs(lat - $2) < 1.4 and abs(lng - $3) < 1.4' : ''}
      order by (q = $1) desc, n desc, updated desc limit 5`, near ? [qq, lat, lng] : [qq]);
  return { ok: true, picks: rows };
}

// ---------------------------------------------------------------- road hazards (Waze-style reports)
const HAZARDS: Record<string, number> = { // type → how long a report lasts (hours)
  breaker: 24 * 180, pothole: 24 * 30, police: 2, accident: 3, flood: 12, other: 24,
};
async function hazardsNear(lat: number, lng: number, r: number) {
  if (!Number.isFinite(lat) || !Number.isFinite(lng)) throw 'Bad location.';
  const km = Math.min(150, Math.max(1, r / 1000)), dLat = km / 111, dLng = km / (111 * Math.max(0.2, Math.cos(lat * Math.PI / 180)));
  const { rows } = await q(`select id, type, lat, lng, heading as h, ups, downs, (extract(epoch from created) * 1000)::bigint as t
      from hazards where expires > now() and not (downs >= 3 and downs > ups)
        and lat between $1 and $2 and lng between $3 and $4
      order by created desc limit 800`, [lat - dLat, lat + dLat, lng - dLng, lng + dLng]);
  return { ok: true, hazards: rows.map((x) => ({ ...x, t: Number(x.t) })) };
}

// ---------------------------------------------------------------- groups: shared trip, votes, arrivals, expenses
async function needMember(code: string, email: string) {
  if (!(await q('select 1 from friend_members where code=$1 and email=$2', [code, email])).rowCount) throw 'You are not in this group.';
}

// ---------------------------------------------------------------- ratings & reviews
const revKey = (n: string, lat: number, lng: number) => String(n).toLowerCase().trim() + '@' + (+lat).toFixed(3) + ',' + (+lng).toFixed(3);
async function reviewsOf(n: string, lat: number, lng: number) {
  const k = revKey(n, lat, lng);
  const { rows } = await q(`select stars, text, uname, (extract(epoch from created) * 1000)::bigint as t from reviews
      where pkey=$1 and status='approved' order by created desc limit 50`, [k]);
  const cnt = rows.length, avg = cnt ? rows.reduce((s, r) => s + r.stars, 0) / cnt : 0;
  return { ok: true, avg: Math.round(avg * 10) / 10, count: cnt, reviews: rows.map((r) => ({ ...r, t: Number(r.t) })) };
}
async function ratingsNear(lat: number, lng: number, r: number) {
  if (!Number.isFinite(lat) || !Number.isFinite(lng)) throw 'Bad location.';
  const km = Math.min(100, Math.max(1, r / 1000)), dLat = km / 111, dLng = km / (111 * Math.max(0.2, Math.cos(lat * Math.PI / 180)));
  const { rows } = await q(`select pkey as k, min(name) as n, avg(lat) as a, avg(lng) as o, round(avg(stars)::numeric, 1)::float as avg, count(*)::int as count
      from reviews where status='approved' and lat between $1 and $2 and lng between $3 and $4
      group by pkey limit 1000`, [lat - dLat, lat + dLat, lng - dLng, lng + dLng]);
  return { ok: true, ratings: rows };
}

// ---------------------------------------------------------------- rentals, guides and gate passes (entered by admins)
const SV_VEHICLES = ['scooter', 'bike', 'car', 'cab', 'jeep', 'van', 'auto', 'cycle'];
const svTime = (v: unknown) => { const t = str(v, 5).trim(); return /^([01]\d|2[0-3]):[0-5]\d$|^24:00$/.test(t) ? t : ''; };
/** Same rules as lib/core/validate.dart in the app. Returns the tidied number, or '' when it is not valid. */
function svMobile(v: string) {
  const t = v.trim();
  if (!/^\+?[\d\s()-]+$/.test(t)) return '';
  let d = t.replace(/\D/g, '');
  if (t.startsWith('+') && !d.startsWith('91')) return /^[1-9]\d{7,14}$/.test(d) ? '+' + d : '';
  if (d.length === 12 && d.startsWith('91')) d = d.slice(2);
  if (d.length === 11 && d.startsWith('0')) d = d.slice(1);
  return /^[6-9]\d{9}$/.test(d) ? d : '';
}
const RTO = new Set(('AN AP AR AS BR CG CH DD DL DN GA GJ HP HR JH JK KA KL LA LD MH ML MN MP MZ NL OD OR PB PY RJ SK TG TN TR TS '
  + 'UA UK UP WB').split(' '));
function svVehicleNo(v: unknown) {
  const t = str(v, 30).toUpperCase().replace(/[\s.-]/g, '');
  const bh = /^(\d{2})BH(\d{4})([A-Z]{1,2})$/.exec(t);
  if (bh) return `${bh[1]} BH ${bh[2]} ${bh[3]}`;
  const m = /^([A-Z]{2})(\d{1,2})([A-Z]{0,3})(\d{4})$/.exec(t);
  if (!m || !RTO.has(m[1]) || m[4] === '0000') return '';
  // Delhi writes the vehicle's class with the office number: DL 3C AB 1234
  if (m[1] === 'DL' && m[3].length === 3) return `DL ${m[2]}${m[3][0]} ${m[3].slice(1)} ${m[4]}`;
  return m.slice(1).filter(Boolean).join(' ');
}
/** Checks what the admin typed; throws a message for the admin when something is wrong. */
function svClean(x: Record<string, any>) {
  const t = (k: string, n: number) => str(x[k], n).trim();
  const kind = t('kind', 10), lat = num(x.lat), lng = num(x.lng);
  if (!['rental', 'guide', 'pass'].includes(kind)) throw 'Choose rental, guide or gate pass.';
  if (!t('name', 120)) throw 'Please give it a name.';
  if (!(Math.abs(lat) <= 90 && Math.abs(lng) <= 180)) throw 'The location is not valid.';
  let phone = t('phone', 60), whatsapp = t('whatsapp', 30);
  const link = t('link', 400);
  // one or more numbers, comma separated; a pass office can also have a landline or helpline
  const nums = phone.split(',').map((p) => p.trim()).filter(Boolean);
  if (kind === 'pass') {
    if (!nums.every((p) => /^\+?[\d\s()-]{3,20}$/.test(p))) throw 'The phone number is not valid.';
  } else if (!nums.every(svMobile)) throw 'The mobile number is not valid.';
  phone = nums.map((p) => (kind === 'pass' ? p : svMobile(p))).join(', ');
  if (whatsapp && !(whatsapp = svMobile(whatsapp))) throw 'The WhatsApp number is not valid.';
  if (kind !== 'pass' && !phone && !whatsapp) throw 'Add a phone or WhatsApp number.';
  if (link && !/^https?:\/\/[^\s]+$/i.test(link)) throw 'The website must start with http:// or https://';
  const opens = svTime(x.opens), closes = svTime(x.closes);
  if (!opens !== !closes) throw 'Give both the opening and the closing time.';
  const days = String(x.closedDays || '').split(',').map((d) => +d).filter((d, i, a) => d >= 1 && d <= 7 && a.indexOf(d) === i).sort();
  const vehicles = kind !== 'rental' || !Array.isArray(x.vehicles) ? [] : x.vehicles.slice(0, 40)
    .map((v: any) => {
      const g = str(v?.g, 30).trim() && v?.t !== 'cycle' ? svVehicleNo(v.g) : '';
      if (!g && str(v?.g, 30).trim() && v?.t !== 'cycle') throw `The vehicle number ${str(v.g, 30)} is not valid.`;
      return { t: SV_VEHICLES.includes(String(v?.t)) ? String(v.t) : 'car', n: str(v?.n, 80).trim(), g, r: str(v?.r, 60).trim() };
    });
  return {
    kind, name: t('name', 120), area: t('area', 120), lat, lng, radius: Math.min(200, Math.max(0, num(x.radiusKm) || 0)),
    address: t('address', 300), phone, whatsapp, opens, closes, closedDays: days.join(','), vehicles,
    covers: t('covers', 500), price: t('price', 120), docs: t('docs', 300),
    daysBefore: Math.min(365, Math.max(0, Math.round(num(x.daysBefore)) || 0)), link, note: t('note', 500),
  };
}
const SV_COLS = `id, kind, name, area, lat, lng, radius_km, address, phone, whatsapp, opens, closes, closed_days, vehicles,
  covers, price, docs, days_before, link, note`;
/** Everything that serves (or applies to) the area within r metres of a point, nearest first. */
async function servicesNear(lat: number, lng: number, r: number) {
  if (!Number.isFinite(lat) || !Number.isFinite(lng)) throw 'Bad location.';
  const km = Math.min(150, Math.max(1, r / 1000)), box = km + 200; // 200 = the largest radius_km
  const dLat = box / 111, dLng = box / (111 * Math.max(0.2, Math.cos(lat * Math.PI / 180)));
  const { rows } = await q(`select ${SV_COLS} from local_services
      where active and lat between $1 and $2 and lng between $3 and $4`, [lat - dLat, lat + dLat, lng - dLng, lng + dLng]);
  const near = rows.map((x) => ({ x, d: hav(lat, lng, +x.lat, +x.lng) })).filter((e) => e.d <= km + +e.x.radius_km);
  near.sort((a, b) => a.d - b.d);
  // a pass must never be cut off by a long list of rental shops
  const passes = near.filter((e) => e.x.kind === 'pass'), rest = near.filter((e) => e.x.kind !== 'pass').slice(0, 300);
  return { ok: true, services: [...passes, ...rest].map((e) => camel(e.x)) };
}

// ---------------------------------------------------------------- contributor points
const BADGES: [number, string][] = [[400, '🏆 Legend'], [150, '🧭 Pathfinder'], [60, '🗺️ Guide'], [20, '🎒 Explorer'], [0, '🌱 Newcomer']];
const badgeOf = (p: number) => (BADGES.find((b) => p >= b[0]) || BADGES[BADGES.length - 1])[1];
const POINTS_SQL = `with r as (
    select email,
      count(*) filter (where coalesce(kind, 'place') = 'place')::int as places,
      count(*) filter (where kind = 'fee')::int as fees,
      count(*) filter (where kind = 'time')::int as times,
      coalesce(sum(jsonb_array_length(coalesce(media, '[]'::jsonb))) filter (where coalesce(kind, 'place') = 'place'), 0)::int as photos
    from requests where status = 'approved' group by email),
  v as (select email, count(*)::int as reviews from reviews where status = 'approved' group by email)
  select coalesce(r.email, v.email) as email, coalesce(places, 0) as places, coalesce(fees, 0) as fees, coalesce(times, 0) as times,
    coalesce(photos, 0) as photos, coalesce(reviews, 0) as reviews,
    coalesce(places, 0) * 10 + coalesce(photos, 0) * 2 + coalesce(fees, 0) * 3 + coalesce(times, 0) * 3 + coalesce(reviews, 0) * 2 as points
  from r full outer join v on v.email = r.email`;
const maskEmail = (e: string) => { const [a, d] = String(e).split('@'); return (a || '').slice(0, 3) + '…' + (d ? '@' + d.split('.')[0] : ''); };

// ---------------------------------------------------------------- live trip sharing page (no sign-in needed)
function livePage(token: string) {
  const t = JSON.stringify(token);
  return `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Live trip · Tour Guide</title>
<link href="https://cdn.jsdelivr.net/npm/maplibre-gl@4.7.1/dist/maplibre-gl.css" rel="stylesheet">
<script src="https://cdn.jsdelivr.net/npm/maplibre-gl@4.7.1/dist/maplibre-gl.js"></script>
<style>html,body{margin:0;height:100%;font-family:system-ui,sans-serif}#m{position:absolute;inset:0}
#c{position:absolute;left:10px;right:10px;bottom:16px;background:#fff;border-radius:16px;padding:14px 16px;box-shadow:0 4px 18px #0004}
#c b{font-size:17px}#s{color:#5d6a61;font-size:14px;margin-top:4px}</style></head><body><div id="m"></div>
<div id="c"><b id="n">Loading…</b><div id="s"></div></div>
<script>
const T=${t};const map=new maplibregl.Map({container:'m',style:'https://tiles.openfreemap.org/styles/liberty',center:[79,22.5],zoom:4});
let me=null,dst=null,first=true;
function ago(ms){const s=Math.round((Date.now()-ms)/1000);return s<60?'just now':s<3600?Math.round(s/60)+' min ago':Math.round(s/3600)+' h ago'}
async function tick(){try{const r=await fetch(new URL('../?action=live&t='+encodeURIComponent(T),location.href));const j=await r.json();
if(!j.ok){document.getElementById('n').textContent='This link is not valid';return}
const nm=j.name||'Your friend';
if(j.ended){document.getElementById('n').textContent=nm+' stopped sharing';document.getElementById('s').textContent='The live trip has ended.';return}
document.getElementById('n').textContent=nm+(j.dest?' → '+j.dest:'');
document.getElementById('s').textContent=(j.at?'Updated '+ago(j.at):'Waiting for the first location…')+(j.eta?' · about '+Math.round(j.eta)+' min to go':'')+(j.spd>1?' · '+Math.round(j.spd*3.6)+' km/h':'');
if(j.lat!=null){const p=[j.lng,j.lat];if(!me){me=new maplibregl.Marker({color:'#1a73e8'}).setLngLat(p).addTo(map)}else me.setLngLat(p)}
if(j.dlat!=null&&!dst){dst=new maplibregl.Marker({color:'#d93025'}).setLngLat([j.dlng,j.dlat]).addTo(map)}
if(first&&j.lat!=null){first=false;const b=new maplibregl.LngLatBounds([j.lng,j.lat],[j.lng,j.lat]);if(j.dlat!=null)b.extend([j.dlng,j.dlat]);map.fitBounds(b,{padding:70,maxZoom:15})}
}catch(e){}setTimeout(tick,15000)}
tick();
</script></body></html>`;
}

// ---------------------------------------------------------------- crash reports (signed in or not)
async function crash(b: Record<string, any>, ip: string) {
  const h = Math.floor(Date.now() / 3600000);
  const n = +(await q(`insert into pass_issued (ip, hour, n) values ($1, $2, 1)
    on conflict (ip, hour) do update set n = pass_issued.n + 1 returning n`, ['crash:' + ip, h])).rows[0].n;
  if (n > 30) return { ok: true }; // quietly drop floods
  let email = '';
  if (b.token) { try { email = (await who(b.token)).email; } catch { /* report anyway */ } }
  await q(`insert into crash_reports (id, email, app_ver, device, error, stack, log) values ($1,$2,$3,$4,$5,$6,$7)`,
    [newId('C'), email, str(b.ver, 40), str(b.device, 500), str(b.error, 2000), str(b.stack, 8000), str(b.log, 20000)]);
  return { ok: true };
}

// ---------------------------------------------------------------- POST actions
async function post(b: Record<string, any>): Promise<Record<string, unknown>> {
  const u = await who(b.token);
  switch (b.action) {
    case 'whoami':
      return { ok: true, email: u.email, admin: u.admin };

    case 'pickSave': { // a signed-in user typed b.q and picked this place from the results
      const qq = pickQ(b.q), name = str(b.name, 120), label = str(b.label, 200);
      const lat = Math.round(num(b.lat) * 1e5) / 1e5, lng = Math.round(num(b.lng) * 1e5) / 1e5;
      if (qq.length < 3 || !name || !Number.isFinite(lat) || !Number.isFinite(lng)) return { ok: true };
      if (qq === name.toLowerCase().replace(/[^\p{L}\p{N}]+/gu, ' ').trim()) return { ok: true }; // typed it exactly: nothing to learn
      await q(`insert into search_picks (q, name, label, lat, lng, n, users) values ($1, $2, $3, $4, $5, 1, array[$6])
        on conflict (q, name, lat, lng) do update set
          n = search_picks.n + (case when $6 = any(search_picks.users) then 0 else 1 end),
          users = case when $6 = any(search_picks.users) then search_picks.users else (search_picks.users || $6)[1:50] end,
          label = excluded.label, updated = now()`, [qq, name, label, lat, lng, u.email]);
      return { ok: true };
    }

    // (putCache was removed: anyone signed in could overwrite the shared place cache. The cache is filled on the server only.)

    case 'pass': // a short-lived app pass for this signed-in user (TomTom proxy, private photos)
      return { ok: true, ...makePass('u:' + u.email) };

    case 'addPlaces': // waits in place_candidates (see addPlaces)
      return { ok: true, added: await addPlaces(u, b.list) };

    case 'crashList': { // admin: the latest crash reports
      needAdmin(u);
      const { rows } = await q(`select id, created, email, app_ver, device, error, stack, log from crash_reports
        order by created desc limit $1 offset $2`, [Math.min(200, +b.limit || 50), Math.max(0, +b.offset || 0)]);
      return { ok: true, items: rows.map(camel) };
    }

    case 'candList': { // admin: places waiting for review, with how many people sent each
      needAdmin(u);
      const { rows } = await q(`select key, min(name) as name, min(category) as category, avg(lat) as lat, avg(lng) as lng,
          count(*)::int as users, min(created) as created from place_candidates group by key order by count(*) desc, min(created) limit 300`);
      return { ok: true, items: rows };
    }

    case 'candReview': { // admin: approve (→ place database) or reject a candidate
      needAdmin(u);
      const key = str(b.key, 200);
      if (b.decision === 'approve') {
        if (!(await promote(key, u.email))) throw 'Candidate not found.';
        dbChanged();
      } else {
        await q('delete from place_candidates where key=$1', [key]);
      }
      return { ok: true };
    }

    case 'dbList': {
      needAdmin(u);
      const s = str(b.q, 60).toLowerCase();
      const where = s ? `where lower(name || ' ' || coalesce(region,'')) like $1` : '';
      const p = s ? ['%' + s.replace(/[%_]/g, '') + '%'] : [];
      const total = +(await q('select count(*) c from place_db')).rows[0].c;
      const matches = s ? +(await q(`select count(*) c from place_db ${where}`, p)).rows[0].c : total;
      const { rows } = await q(`select id, name, region, category, lat, lng, source, added_by, added, active from place_db ${where}
        order by added desc nulls last, id desc limit 200`, p);
      return {
        ok: true, total, matches,
        places: rows.map((r) => ({ ...camel(r), active: r.active !== false, bad: r.lat == null || r.lng == null })),
      };
    }

    case 'dbSetActive': {
      needAdmin(u);
      const r = await q('update place_db set active=$2 where id=$1', [str(b.id, 40), !!b.active]);
      if (!r.rowCount) throw 'Place not found.';
      dbChanged();
      return { ok: true };
    }

    case 'submit': {
      const x = b.req || {}, lat = num(x.lat), lng = num(x.lng);
      if (!str(x.name, 120).trim()) throw 'Please give the place a name.';
      if (!(Math.abs(lat) <= 90 && Math.abs(lng) <= 180)) throw 'The pin location is not valid.';
      const id = newId('R');
      await q(`insert into requests (id, email, name, category, description, lat, lng, media, status, kind, fee, ownership, season, tod, tip)
        values ($1,$2,$3,$4,$5,$6,$7,'[]','uploading','place',$8,$9,$10,$11,$12)`,
      [id, u.email, str(x.name, 120), str(x.category, 40), str(x.description, 2000), lat, lng, str(x.fee, 120),
        x.ownership === 'private' ? 'private' : 'public', pick(x.season, SEASONS), pick(x.tod, TODS), str(x.tip, 200)]);
      return { ok: true, id };
    }

    case 'submitFee': {
      const x = b.req || {}, lat = num(x.lat), lng = num(x.lng);
      if (!str(x.name, 120).trim() || !(Math.abs(lat) <= 90 && Math.abs(lng) <= 180)) throw 'Place details are missing.';
      if (!str(x.fee, 120).trim()) throw 'Please give the entry fee.';
      const id = newId('F');
      await q(`insert into requests (id, email, name, category, description, lat, lng, media, status, kind, fee)
        values ($1,$2,$3,$4,$5,$6,$7,'[]','pending','fee',$8)`,
      [id, u.email, str(x.name, 120), str(x.category, 40), str(x.note, 500), lat, lng, str(x.fee, 120)]);
      return { ok: true, id };
    }

    case 'submitTime': {
      const x = b.req || {}, lat = num(x.lat), lng = num(x.lng), ts = pick(x.season, SEASONS), tt = pick(x.tod, TODS);
      if (!str(x.name, 120).trim() || !(Math.abs(lat) <= 90 && Math.abs(lng) <= 180)) throw 'Place details are missing.';
      if (!ts && !tt) throw 'Please choose a season or a time of day.';
      const id = newId('T');
      await q(`insert into requests (id, email, name, category, description, lat, lng, media, status, kind, season, tod, tip)
        values ($1,$2,$3,$4,'',$5,$6,'[]','pending','time',$7,$8,$9)`,
      [id, u.email, str(x.name, 120), str(x.category, 40), lat, lng, ts, tt, str(x.tip, 200)]);
      return { ok: true, id };
    }

    case 'upload': { // one photo / video at a time
      const r = (await q('select email, status, media from requests where id=$1', [str(b.id, 40)])).rows[0];
      if (!r || r.email !== u.email || r.status !== 'uploading') throw 'Request not found.';
      const media = Array.isArray(r.media) ? r.media : [];
      if (media.length >= MAX_FILES) throw 'Too many files.';
      const m = await putFile('requests/' + str(b.id, 40), b.file || {});
      const upd = await q(`update requests set media = coalesce(media,'[]'::jsonb) || $2::jsonb where id=$1 returning media`, [str(b.id, 40), JSON.stringify([m])]);
      return { ok: true, media: upd.rows[0].media };
    }

    case 'uploadUrl': { // presigned PUT: the phone sends the file straight to storage (no base64 through the function)
      const id = str(b.id, 40), type = str(b.type, 80);
      const r = (await q('select email, status, media from requests where id=$1', [id])).rows[0];
      if (!r || r.email !== u.email || r.status !== 'uploading') throw 'Request not found.';
      if ((Array.isArray(r.media) ? r.media : []).length >= MAX_FILES) throw 'Too many files.';
      if (!/^(image|video)\//.test(type)) throw 'Only photos and videos are allowed.';
      const size = Math.round(num(b.size));
      if (!(size > 0) || size > MAX_FILE_BYTES) throw 'File too large.';
      const key = `requests/${id}/${randomUUID()}-${str(b.name, 60).replace(/[^\w.-]+/g, '_') || 'file'}`;
      const url = await getSignedUrl(storage(), new PutObjectCommand({ Bucket: BUCKET, Key: key, ContentType: type, ContentLength: size }), { expiresIn: 900 });
      return { ok: true, url, key };
    }

    case 'uploadDone': { // the presigned upload finished: check the file really is there, then add it to the request
      const id = str(b.id, 40), key = str(b.key, 300);
      if (!key.startsWith(`requests/${id}/`) || !/^requests\/[\w.-]+\/[\w.-]+$/.test(key)) throw 'Bad file.';
      const r = (await q('select email, status, media from requests where id=$1', [id])).rows[0];
      if (!r || r.email !== u.email || r.status !== 'uploading') throw 'Request not found.';
      const media = Array.isArray(r.media) ? r.media : [];
      if (media.length >= MAX_FILES) throw 'Too many files.';
      let head;
      try { head = await storage().send(new HeadObjectCommand({ Bucket: BUCKET, Key: key })); } catch { throw 'The upload did not arrive. Please try again.'; }
      if ((head.ContentLength || 0) > MAX_FILE_BYTES) {
        await storage().send(new DeleteObjectCommand({ Bucket: BUCKET, Key: key })).catch(() => {});
        throw 'File too large.';
      }
      const m = { id: 'n:' + key, type: String(head.ContentType || '').startsWith('video') ? 'video' : 'image' };
      const upd = await q(`update requests set media = coalesce(media,'[]'::jsonb) || $2::jsonb where id=$1 returning media`, [id, JSON.stringify([m])]);
      return { ok: true, media: upd.rows[0].media };
    }

    case 'finish': {
      const r = await q(`update requests set status='pending' where id=$1 and email=$2`, [str(b.id, 40), u.email]);
      if (!r.rowCount) throw 'Request not found.';
      return { ok: true };
    }

    case 'support': {
      const it = b.item || {};
      const ty = ['problem', 'question', 'idea', 'feedback'].includes(it.type) ? it.type : 'feedback';
      const msg = str(it.message, 3000).trim();
      if (msg.length < 5) throw 'Please write a few words.';
      const recent = +(await q(`select count(*) c from support where email=$1 and created > now() - interval '1 hour'`, [u.email])).rows[0].c;
      if (recent >= 10) throw 'Too many messages in the last hour. Please try again later.';
      const sid = newId('S');
      const media = it.file && it.file.data ? [await putFile('support/' + sid, it.file, true)] : [];
      await q(`insert into support (id, email, name, type, message, device, page, media, status, log)
        values ($1,$2,$3,$4,$5,$6,$7,$8,'open',$9)`,
      [sid, u.email, str(it.name, 80), ty, msg, str(it.device, 2000), str(it.page, 200), JSON.stringify(media), str(it.log, 8000)]);
      return { ok: true, id: sid };
    }

    case 'mySupport': {
      const { rows } = await q(`select id, created, email, name, type, message, page, media, status, reply, replied_at
        from support where email=$1 order by created desc limit 200`, [u.email]);
      return { ok: true, items: rows.map(camel) };
    }

    case 'supportList': {
      needAdmin(u);
      const f = str(b.status, 20) || 'open';
      const open = +(await q(`select count(*) c from support where coalesce(status,'open') <> 'resolved'`)).rows[0].c;
      const where = f === 'all' ? '' : f === 'resolved' ? `where status = 'resolved'` : `where coalesce(status,'open') <> 'resolved'`;
      const { rows } = await q(`select * from support ${where} order by created desc limit 500`);
      return { ok: true, open, items: rows.map(camel) };
    }

    case 'supportUpdate': {
      needAdmin(u);
      const id = str(b.id, 40);
      if (!(await q('select 1 from support where id=$1', [id])).rowCount) throw 'Message not found.';
      if (b.status === 'open' || b.status === 'resolved') await q('update support set status=$2 where id=$1', [id, b.status]);
      if (b.reply != null) await q('update support set reply=$2, replied_by=$3, replied_at=now() where id=$1', [id, str(b.reply, 1500), u.email]);
      return { ok: true };
    }

    case 'mine': {
      const { rows } = await q('select * from requests where email=$1 order by created desc limit 300', [u.email]);
      return { ok: true, requests: rows.map(camel) };
    }

    case 'list': {
      needAdmin(u);
      const st = str(b.status, 20) || 'pending';
      if (st === 'places') {
        const { rows } = await q('select * from places order by approved_at desc nulls last');
        return { ok: true, places: rows.map(camel) };
      }
      const { rows } = await q('select * from requests where status=$1 order by created desc', [st]);
      return { ok: true, requests: rows.map(camel) };
    }

    case 'review': {
      needAdmin(u);
      const db = await pool.connect();
      let pid = '';
      try {
        await db.query('begin');
        const rr = (await db.query('select * from requests where id=$1 for update', [str(b.id, 40)])).rows[0];
        if (!rr) throw 'Request not found.';
        if (rr.status !== 'pending') throw 'This request was already reviewed.';
        const val = (k: string, def: unknown) => (b[k] != null ? b[k] : def);
        if (b.decision === 'approve' && rr.kind === 'fee') {
          await upsertInfo(db, rr.name, +rr.lat, +rr.lng, { fee: str(val('fee', rr.fee), 120) }, rr.email, u.email);
        } else if (b.decision === 'approve' && rr.kind === 'time') {
          await upsertInfo(db, rr.name, +rr.lat, +rr.lng, {
            season: pick(val('season', rr.season), SEASONS), tod: pick(val('tod', rr.tod), TODS), tip: str(val('tip', rr.tip), 200),
          }, rr.email, u.email);
        } else if (b.decision === 'approve') {
          pid = newId('P');
          const drop: string[] = Array.isArray(b.drop) ? b.drop.map(String) : [];
          const media = (Array.isArray(rr.media) ? rr.media : []).filter((m: { id: string }) => !drop.includes(m.id));
          await db.query(`insert into places (id, name, category, description, lat, lng, media, added_by, approved_by, approved_at, active, fee, ownership, season, tod, tip)
            values ($1,$2,$3,$4,$5,$6,$7,$8,$9,now(),true,$10,$11,$12,$13,$14)`,
          [pid, str(b.name || rr.name, 120), str(b.category || rr.category, 40), str(val('description', rr.description), 2000),
            Number.isFinite(num(b.lat)) ? num(b.lat) : rr.lat, Number.isFinite(num(b.lng)) ? num(b.lng) : rr.lng,
            JSON.stringify(media), rr.email, u.email, str(val('fee', rr.fee), 120),
            (b.ownership || rr.ownership) === 'private' ? 'private' : 'public',
            pick(val('season', rr.season), SEASONS), pick(val('tod', rr.tod), TODS), str(val('tip', rr.tip), 200)]);
        }
        await db.query(`update requests set status=$2, admin_note=$3, reviewed_by=$4, reviewed_at=now(), place_id=$5 where id=$1`,
          [rr.id, b.decision === 'approve' ? 'approved' : 'rejected', str(b.note, 500), u.email, pid]);
        await db.query('commit');
      } catch (e) {
        await db.query('rollback').catch(() => {});
        throw e;
      } finally {
        db.release();
      }
      dbChanged();
      return { ok: true, placeId: pid };
    }

    case 'deleteReq': {
      needAdmin(u);
      const r = (await q('delete from requests where id=$1 returning media', [str(b.id, 40)])).rows[0];
      if (!r) throw 'Request not found.';
      await dropFiles(r.media);
      return { ok: true };
    }

    case 'setActive': {
      needAdmin(u);
      const r = await q('update places set active=$2 where id=$1', [str(b.id, 40), !!b.active]);
      if (!r.rowCount) throw 'Place not found.';
      dbChanged();
      return { ok: true };
    }

    // ---- trip video access ----
    case 'videoStatus':
      return await videoStatus(u);

    case 'videoStart': // about to make a video: count it FIRST and get a ticket for it (Save / Share need the ticket)
    case 'videoUse': { // (older apps call this after making the video: counted the same way)
      await settlePayments(u.email);
      const kind = await countVideo(u);
      if (!kind) throw 'Your free video is used. Subscribe to make more videos.';
      const nonce = randomUUID(), exp = Date.now() + 30 * 60 * 1000;
      await q('insert into video_tickets (nonce, email, kind) values ($1,$2,$3)', [nonce, u.email, kind]);
      return { ...(await videoStatus(u)), ticket: seal(['vt', u.email, exp, nonce]), ticketExp: exp, usedAs: kind };
    }

    case 'videoPay': { // a Razorpay order for one subscription period + a link to its checkout page (/pay/<token>)
      const price = PRICE(), days = DAYS();
      // reuse a fresh unpaid order instead of making a new one every tap
      const old = (await q(`select id from video_payments where email=$1 and status='created' and amount=$2 and days=$3
        and id like 'order\\_%' and created > now() - interval '30 minutes' order by created desc limit 1`, [u.email, price, days])).rows[0];
      if (old) return { ok: true, id: old.id, page: payToken(u.email, old.id) };
      const o = await rzp('orders', {
        amount: price * 100, // paise
        currency: 'INR',
        receipt: ('tv_' + Date.now().toString(36) + '_' + randomUUID().slice(0, 8)).slice(0, 40),
        notes: { email: u.email, days: String(days), app: 'tour-guide-video' },
      });
      const id = str(o.id, 60);
      if (!id.startsWith('order_')) throw 'The payment service did not answer. Please try again.';
      await q(`insert into video_payments (id, email, amount, days) values ($1,$2,$3,$4)`, [id, u.email, price, days]);
      return { ok: true, id, page: payToken(u.email, id) };
    }

    case 'videoFreeList': { // admin: people with free video access
      needAdmin(u);
      const { rows } = await q(`select email, note, comp_by, comp_at, videos, paid_until from video_access
        where comp order by comp_at desc nulls last limit 500`);
      return { ok: true, users: rows.map(camel) };
    }

    // ------------------------------------------------ friends' locations (groups of up to 10)
    case 'fgList': {
      const { rows } = await q(`select g.code, g.name, g.owner = $1 as owner,
          (select count(*) from friend_members x where x.code = g.code)::int as n
        from friend_groups g join friend_members m on m.code = g.code and m.email = $1 order by m.joined`, [u.email]);
      return { ok: true, groups: rows };
    }

    case 'fgCreate': {
      const mine = (await q('select count(*)::int as n from friend_groups where owner=$1', [u.email])).rows[0].n;
      if (mine >= 10) throw 'You can make up to 10 groups.';
      const abc = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; // no 0/O, 1/I: easy to read out
      let code = '';
      for (let t = 0; t < 8; t++) {
        code = Array.from({ length: 6 }, () => abc[Math.floor(Math.random() * abc.length)]).join('');
        if (!(await q('select 1 from friend_groups where code=$1', [code])).rowCount) break;
      }
      await q('insert into friend_groups (code, name, owner) values ($1, $2, $3)', [code, str(b.name, 60) || 'My group', u.email]);
      await q('insert into friend_members (code, email, name) values ($1, $2, $3)', [code, u.email, str(b.me, 80)]);
      return { ok: true, code };
    }

    case 'fgJoin': {
      const code = str(b.code, 12).toUpperCase().replace(/[^A-Z0-9]/g, '');
      if (!(await q('select 1 from friend_groups where code=$1', [code])).rowCount) throw 'No group with this ID. Check it and try again.';
      const already = !!(await q('select 1 from friend_members where code=$1 and email=$2', [code, u.email])).rowCount;
      const n = (await q('select count(*)::int as n from friend_members where code=$1', [code])).rows[0].n;
      if (!already && n >= 10) throw 'This group is full (10 people).';
      const sharing = !!(await q('select 1 from friend_members where email=$1 and sharing', [u.email])).rowCount;
      await q(`insert into friend_members (code, email, name, sharing) values ($1, $2, $3, $4)
        on conflict (code, email) do update set name = coalesce(nullif($3, ''), friend_members.name)`, [code, u.email, str(b.me, 80), sharing]);
      return { ok: true, code };
    }

    case 'fgLeave': {
      const code = str(b.code, 12);
      await q('delete from friend_members where code=$1 and email=$2', [code, u.email]);
      // the last one out removes the group
      await q('delete from friend_groups g where code=$1 and not exists (select 1 from friend_members m where m.code=g.code)', [code]);
      return { ok: true };
    }

    case 'fgPut': { // my location, to all my groups (on=false: stop sharing)
      if (!b.on) {
        await q('update friend_members set sharing=false, lat=null, lng=null, at=null where email=$1', [u.email]);
        await q('delete from friend_trail where email=$1', [u.email]);
        return { ok: true };
      }
      const now = Date.now();
      // a point's time from the phone: not in the future, not older than 12 hours
      const when = (t: unknown) => {
        const v = num(t);
        return Number.isFinite(v) && v > now - 12 * 3600e3 ? Math.min(v, now) : NaN;
      };
      const okLL = (lat: number, lng: number) =>
        Number.isFinite(lat) && Number.isFinite(lng) && Math.abs(lat) <= 90 && Math.abs(lng) <= 180;
      // points recorded while there was no signal, sent together now (oldest first, at most 300)
      const pts = (Array.isArray(b.pts) ? b.pts : []).slice(-300)
        .map((p: any) => ({ lat: num(p?.lat), lng: num(p?.lng), t: when(p?.t), acc: num(p?.acc) }))
        .filter((p: any) => okLL(p.lat, p.lng) && Number.isFinite(p.t));
      const lat = num(b.lat), lng = num(b.lng);
      const hasNow = okLL(lat, lng);
      if (!hasNow && !pts.length) throw 'Bad location.';
      const t = hasNow ? (Number.isFinite(when(b.t)) ? when(b.t) : now) : pts[pts.length - 1].t;
      if (hasNow) pts.push({ lat, lng, t, acc: num(b.acc) });
      if (pts.length) {
        await q(`insert into friend_trail (email, at, lat, lng, acc)
          select $1, to_timestamp(x.t / 1000.0), x.lat, x.lng, x.acc
          from jsonb_to_recordset($2::jsonb) as x(t double precision, lat double precision, lng double precision, acc real)
          on conflict (email, at) do nothing`,
          [u.email, JSON.stringify(pts.map((p: any) => ({ t: p.t, lat: p.lat, lng: p.lng, acc: Number.isFinite(p.acc) ? p.acc : null })))]);
      }
      await q(`delete from friend_trail where email=$1 and at < now() - interval '12 hours'`, [u.email]);
      // the newest point is where I am (an older batch never replaces a newer location)
      const last = hasNow ? { lat, lng, acc: num(b.acc) } : pts[pts.length - 1];
      const h = hasNow ? num(b.h) : NaN, spd = hasNow ? num(b.spd) : NaN;
      await q(`update friend_members set sharing=true, lat=$2, lng=$3, acc=$4, heading=$5, speed=$6, at=to_timestamp($7 / 1000.0)
        where email=$1 and (at is null or at <= to_timestamp($7 / 1000.0) or not sharing)`,
        [u.email, last.lat, last.lng, Number.isFinite(last.acc) ? last.acc : null, Number.isFinite(h) ? h : null,
          Number.isFinite(spd) ? spd : null, t]);
      return { ok: true, saved: pts.length };
    }

    case 'fgLocs': { // the group's members; locations of those sharing in the last 12 hours, with their recent road
      const code = str(b.code, 12);
      if (!(await q('select 1 from friend_members where code=$1 and email=$2', [code, u.email])).rowCount) throw 'You are not in this group.';
      // 12 hours (not 1): someone out of signal in the hills still shows where they were last seen, and when
      const { rows } = await q(`select email, name,
          case when sharing and at > now() - interval '12 hours' then lat end as lat,
          case when sharing and at > now() - interval '12 hours' then lng end as lng,
          case when sharing and at > now() - interval '12 hours' then acc end as acc,
          case when sharing and at > now() - interval '12 hours' then heading end as h,
          case when sharing and at > now() - interval '12 hours' then speed end as spd,
          case when sharing and at > now() - interval '12 hours' then (extract(epoch from at) * 1000)::bigint else 0 end as at
        from friend_members where code=$1 order by joined`, [code]);
      // the last 3 hours of road of each member sharing (fewer points: at most 80 each)
      const tr = (await q(`select t.email, t.lat, t.lng, (extract(epoch from t.at) * 1000)::bigint as t
        from friend_trail t join friend_members m on m.email = t.email and m.code = $1 and m.sharing
        where t.at > now() - interval '3 hours' order by t.email, t.at`, [code])).rows;
      const by = new Map<string, any[]>();
      for (const r of tr) {
        const l = by.get(r.email) ?? [];
        l.push([Math.round(r.lat * 1e5) / 1e5, Math.round(r.lng * 1e5) / 1e5, Number(r.t)]);
        by.set(r.email, l);
      }
      const thin = (l: any[]) => (l.length <= 80 ? l : l.filter((_, i) => i % Math.ceil(l.length / 80) === 0 || i === l.length - 1));
      return {
        ok: true,
        members: rows.map((r) => ({ ...r, at: Number(r.at) || 0, ...(r.lat != null && by.has(r.email) ? { trail: thin(by.get(r.email)!) } : {}) })),
      };
    }

    case 'videoFreeSet': { // admin: give / take away free video access
      needAdmin(u);
      const email = str(b.email, 200).trim().toLowerCase();
      if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) throw 'Enter a valid email address.';
      const on = !!b.on;
      await q(`insert into video_access (email, comp, comp_by, comp_at, note, updated) values ($1, $2, $3, case when $2 then now() end, $4, now())
        on conflict (email) do update set comp=$2, comp_by=case when $2 then $3 else video_access.comp_by end,
        comp_at=case when $2 then now() else video_access.comp_at end, note=coalesce(nullif($4,''), video_access.note), updated=now()`,
        [email, on, u.email, str(b.note, 200)]);
      return { ok: true };
    }

    // ------------------------------------------------ road hazards
    case 'hzAdd': { // one tap while navigating: speed breaker / pothole / police / accident / flood
      const type = Object.keys(HAZARDS).includes(String(b.type)) ? String(b.type) : 'other';
      const lat = num(b.lat), lng = num(b.lng), h = num(b.h);
      if (!(Math.abs(lat) <= 90 && Math.abs(lng) <= 180)) throw 'Bad location.';
      const n = (await q(`select count(*)::int as n from hazards where email=$1 and created > now() - interval '1 hour'`, [u.email])).rows[0].n;
      if (n >= 30) throw 'Too many reports in an hour. Thanks for helping — try again later.';
      // the same thing reported again close by: count it as a confirmation
      const d = 0.0006; // ~60 m
      const same = (await q(`select id from hazards where type=$1 and expires > now() and abs(lat-$2) < $4 and abs(lng-$3) < $4 limit 1`,
        [type, lat, lng, d])).rows[0];
      if (same) {
        await q(`update hazards set ups = ups + case when $2 = any(voters) or email=$2 then 0 else 1 end,
            voters = case when $2 = any(voters) then voters else (voters || $2)[1:100] end,
            expires = greatest(expires, now() + make_interval(hours => $3)) where id=$1`, [same.id, u.email, HAZARDS[type]]);
        return { ok: true, id: same.id, merged: true };
      }
      const id = newId('H');
      await q(`insert into hazards (id, type, lat, lng, heading, email, expires) values ($1,$2,$3,$4,$5,$6, now() + make_interval(hours => $7))`,
        [id, type, lat, lng, Number.isFinite(h) ? h : null, u.email, HAZARDS[type]]);
      return { ok: true, id };
    }

    case 'hzVote': { // "still there" / "not there any more"
      const id = str(b.id, 40), up = !!b.up;
      const r = await q(`update hazards set ${up ? 'ups = ups + 1' : 'downs = downs + 1'}, voters = (voters || $2)[1:100]
          where id=$1 and not ($2 = any(voters)) and email <> $2`, [id, u.email]);
      if (!up) await q(`update hazards set expires = now() where id=$1 and downs >= 3 and downs > ups`, [id]);
      return { ok: true, counted: !!r.rowCount };
    }

    // ------------------------------------------------ trip templates (admin-curated)
    case 'tplSave': {
      needAdmin(u);
      const t = b.trip;
      if (!t || typeof t !== 'object' || !Array.isArray(t.places) || !t.places.length) throw 'The trip has no places.';
      const txt = JSON.stringify(t);
      if (txt.length > 400000) throw 'The trip is too big for a template.';
      const id = str(b.id, 40) || newId('TP');
      await q(`insert into trip_templates (id, title, dest, lat, lng, days, about, trip, by_email) values ($1,$2,$3,$4,$5,$6,$7,$8,$9)
        on conflict (id) do update set title=$2, dest=$3, lat=$4, lng=$5, days=$6, about=$7, trip=$8, active=true`,
      [id, str(b.title, 80) || str(t.name, 80), str(t.name, 80), num(t.lat), num(t.lng), Math.min(14, Math.max(1, Math.round(num(b.days)) || 1)),
        str(b.about, 300), txt, u.email]);
      return { ok: true, id };
    }

    case 'tplDel': {
      needAdmin(u);
      await q('update trip_templates set active=false where id=$1', [str(b.id, 40)]);
      return { ok: true };
    }

    // ------------------------------------------------ group trips
    case 'gtGet': { // the group's shared trip, votes and who reached which stop
      const code = str(b.code, 12);
      await needMember(code, u.email);
      const t = (await q('select trip_id, trip, by_email, (extract(epoch from updated) * 1000)::bigint as t from group_trips where code=$1', [code])).rows[0];
      const votes = (await q(`select place, sum(case when vote > 0 then 1 else 0 end)::int as up, sum(case when vote < 0 then 1 else 0 end)::int as down,
          max(case when email = $2 then vote else 0 end)::int as mine from group_votes where code=$1 group by place`, [code, u.email])).rows;
      const reached = (await q(`select place, email, name, (extract(epoch from at) * 1000)::bigint as at from group_reached where code=$1 order by at`, [code])).rows
        .map((r) => ({ ...r, at: Number(r.at) }));
      return { ok: true, trip: t ? t.trip : null, tripId: t?.trip_id || '', by: t?.by_email || '', t: t ? Number(t.t) : 0, votes, reached };
    }

    case 'gtSet': { // share my trip with the group (replaces the group's trip)
      const code = str(b.code, 12);
      await needMember(code, u.email);
      const t = b.trip;
      if (!t || typeof t !== 'object' || !Array.isArray(t.places)) throw 'Bad trip.';
      const txt = JSON.stringify(t);
      if (txt.length > 400000) throw 'The trip is too big to share.';
      await q(`insert into group_trips (code, trip_id, trip, by_email, updated) values ($1,$2,$3,$4,now())
        on conflict (code) do update set trip_id=$2, trip=$3, by_email=$4, updated=now()`, [code, str(t.id, 40), txt, u.email]);
      if (b.fresh) {
        await q('delete from group_votes where code=$1', [code]);
        await q('delete from group_reached where code=$1', [code]);
      }
      return { ok: true };
    }

    case 'gtClear': {
      const code = str(b.code, 12);
      await needMember(code, u.email);
      await q('delete from group_trips where code=$1', [code]);
      await q('delete from group_votes where code=$1', [code]);
      await q('delete from group_reached where code=$1', [code]);
      return { ok: true };
    }

    case 'gtVote': {
      const code = str(b.code, 12), place = str(b.place, 200), v = Math.sign(num(b.vote)) || 0;
      await needMember(code, u.email);
      if (!place) throw 'Bad place.';
      if (!v) await q('delete from group_votes where code=$1 and place=$2 and email=$3', [code, place, u.email]);
      else await q(`insert into group_votes (code, place, email, vote) values ($1,$2,$3,$4)
        on conflict (code, place, email) do update set vote=$4`, [code, place, u.email, v]);
      return { ok: true };
    }

    case 'gtReach': { // I reached this stop
      const code = str(b.code, 12), place = str(b.place, 200);
      await needMember(code, u.email);
      if (!place) throw 'Bad place.';
      await q(`insert into group_reached (code, place, email, name) values ($1,$2,$3,
          coalesce((select name from friend_members where code=$1 and email=$3), ''))
        on conflict (code, place, email) do nothing`, [code, place, u.email]);
      return { ok: true };
    }

    case 'exList': {
      const code = str(b.code, 12);
      await needMember(code, u.email);
      const ex = (await q(`select id, email, name, amount::float as amount, note, (extract(epoch from created) * 1000)::bigint as t
          from group_expenses where code=$1 order by created desc limit 500`, [code])).rows.map((r) => ({ ...r, t: Number(r.t) }));
      const members = (await q('select email, name from friend_members where code=$1 order by joined', [code])).rows;
      return { ok: true, expenses: ex, members };
    }

    case 'exAdd': {
      const code = str(b.code, 12), amt = Math.round(num(b.amount) * 100) / 100;
      await needMember(code, u.email);
      if (!(amt > 0 && amt < 1e7)) throw 'Enter an amount.';
      const id = newId('E');
      await q(`insert into group_expenses (id, code, email, name, amount, note) values ($1,$2,$3,
          coalesce((select name from friend_members where code=$2 and email=$3), ''),$4,$5)`, [id, code, u.email, amt, str(b.note, 120)]);
      return { ok: true, id };
    }

    case 'exDel': {
      const code = str(b.code, 12);
      await needMember(code, u.email);
      const r = await q('delete from group_expenses where id=$1 and code=$2 and email=$3', [str(b.id, 40), code, u.email]);
      if (!r.rowCount) throw 'You can delete only what you added.';
      return { ok: true };
    }

    // ------------------------------------------------ live trip sharing (SOS link)
    case 'lsStart': {
      const hours = Math.round(Math.min(24 * 14, Math.max(1, num(b.hours) || 24)));
      await q('update live_shares set active=false where email=$1 and active', [u.email]);
      const token = (randomUUID() + randomUUID()).replace(/-/g, '');
      const dlat = num(b.dlat), dlng = num(b.dlng);
      await q(`insert into live_shares (token, email, name, dest, dlat, dlng, expires) values ($1,$2,$3,$4,$5,$6, now() + make_interval(hours => $7))`,
        [token, u.email, str(b.name, 80), str(b.dest, 120), Number.isFinite(dlat) ? dlat : null, Number.isFinite(dlng) ? dlng : null, hours]);
      return { ok: true, token };
    }

    case 'lsPut': {
      const lat = num(b.lat), lng = num(b.lng), h = num(b.h), spd = num(b.spd), eta = num(b.eta);
      if (!(Math.abs(lat) <= 90 && Math.abs(lng) <= 180)) throw 'Bad location.';
      const r = await q(`update live_shares set lat=$3, lng=$4, heading=$5, speed=$6, eta_min=$7, at=now()
          where token=$1 and email=$2 and active and expires > now()`,
        [str(b.token, 80), u.email, lat, lng, Number.isFinite(h) ? h : null, Number.isFinite(spd) ? spd : null, Number.isFinite(eta) ? eta : null]);
      return { ok: true, live: !!r.rowCount };
    }

    case 'lsStop': {
      await q('update live_shares set active=false where token=$1 and email=$2', [str(b.token, 80), u.email]);
      return { ok: true };
    }

    // ------------------------------------------------ ratings & reviews
    case 'rvAdd': {
      const n = str(b.name, 120).trim(), lat = num(b.lat), lng = num(b.lng), stars = Math.round(num(b.stars));
      if (!n || !(Math.abs(lat) <= 90 && Math.abs(lng) <= 180)) throw 'Place details are missing.';
      if (!(stars >= 1 && stars <= 5)) throw 'Choose 1 to 5 stars.';
      const k = revKey(n, lat, lng);
      await q(`insert into reviews (id, pkey, name, lat, lng, email, uname, stars, text) values ($1,$2,$3,$4,$5,$6,$7,$8,$9)
        on conflict (pkey, email) do update set stars=$8, text=$9, uname=$7, status='pending', created=now(), reviewed_by=null, reviewed_at=null`,
      [newId('V'), k, n, lat, lng, u.email, str(b.uname, 60), stars, str(b.text, 300)]);
      return { ok: true };
    }

    case 'rvMine': {
      const n = str(b.name, 120), lat = num(b.lat), lng = num(b.lng);
      const r = (await q('select stars, text, status from reviews where pkey=$1 and email=$2', [revKey(n, lat, lng), u.email])).rows[0];
      return { ok: true, review: r || null };
    }

    case 'rvList': {
      needAdmin(u);
      const st = ['pending', 'approved', 'rejected'].includes(String(b.status)) ? String(b.status) : 'pending';
      const { rows } = await q(`select id, name, lat, lng, email, uname, stars, text, status, created from reviews where status=$1
        order by created desc limit 300`, [st]);
      return { ok: true, reviews: rows };
    }

    case 'rvReview': {
      needAdmin(u);
      const r = await q(`update reviews set status=$2, reviewed_by=$3, reviewed_at=now() where id=$1`,
        [str(b.id, 40), b.decision === 'approve' ? 'approved' : 'rejected', u.email]);
      if (!r.rowCount) throw 'Review not found.';
      return { ok: true };
    }

    // ------------------------------------------------ rentals, guides and gate passes (admin)
    case 'svList': {
      needAdmin(u);
      const s = str(b.q, 60).toLowerCase().replace(/[%_\\]/g, '');
      const { rows } = await q(`select ${SV_COLS}, active, by_email, updated from local_services
        where lower(name || ' ' || area || ' ' || address) like $1 order by updated desc limit 500`, ['%' + s + '%']);
      return { ok: true, services: rows.map(camel) };
    }

    case 'svSave': { // add a new one, or change the one with b.id
      needAdmin(u);
      const x = svClean(b.item || {}), id = str(b.id, 60) || newId('L');
      await q(`insert into local_services (id, kind, name, area, lat, lng, radius_km, address, phone, whatsapp, opens, closes,
          closed_days, vehicles, covers, price, docs, days_before, link, note, by_email)
        values ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16,$17,$18,$19,$20,$21)
        on conflict (id) do update set kind=$2, name=$3, area=$4, lat=$5, lng=$6, radius_km=$7, address=$8, phone=$9, whatsapp=$10,
          opens=$11, closes=$12, closed_days=$13, vehicles=$14, covers=$15, price=$16, docs=$17, days_before=$18, link=$19, note=$20,
          by_email=$21, updated=now()`,
      [id, x.kind, x.name, x.area, x.lat, x.lng, x.radius, x.address, x.phone, x.whatsapp, x.opens, x.closes, x.closedDays,
        JSON.stringify(x.vehicles), x.covers, x.price, x.docs, x.daysBefore, x.link, x.note, u.email]);
      return { ok: true, id };
    }

    case 'svSetActive': {
      needAdmin(u);
      const r = await q('update local_services set active=$2, updated=now() where id=$1', [str(b.id, 60), !!b.active]);
      if (!r.rowCount) throw 'Not found.';
      return { ok: true };
    }

    case 'svDel': {
      needAdmin(u);
      await q('delete from local_services where id=$1', [str(b.id, 60)]);
      return { ok: true };
    }

    // ------------------------------------------------ contributor points
    case 'points': {
      const r = (await q(`select * from (${POINTS_SQL}) x where email=$1`, [u.email])).rows[0] ||
        { places: 0, fees: 0, times: 0, photos: 0, reviews: 0, points: 0 };
      const next = [...BADGES].reverse().find((x) => x[0] > r.points);
      return { ok: true, ...r, email: undefined, badge: badgeOf(r.points), next: next ? { at: next[0], badge: next[1] } : null };
    }
  }
  throw 'Unknown action.';
}

// ---------------------------------------------------------------- TomTom proxy (the key never leaves the server)
const TT_PATHS = [/^search\/2\//, /^routing\/1\//, /^map\/1\/tile\//, /^traffic\/map\/4\/tile\//];
/** Counts one proxy request for this pass in Postgres (shared by every function instance): ~600 a minute
 * (a map screen loads many tiles), 30 000 a day. Old rows are cleaned now and then. */
async function ttLimited(whom: string) {
  const m = Math.floor(Date.now() / 60000);
  const n = +(await q(`insert into tt_usage (who, minute, n) values ($1, $2, 1)
    on conflict (who, minute) do update set n = tt_usage.n + 1 returning n`, [whom, m])).rows[0].n;
  if (n > 600) return true;
  if (n === 1) {
    if (Math.random() < 0.02) await q('delete from tt_usage where minute < $1', [m - 2 * 1440]);
    const day = +(await q('select coalesce(sum(n),0) s from tt_usage where who=$1 and minute > $2', [whom, m - 1440])).rows[0].s;
    if (day > 30000) return true;
  }
  return false;
}
/** Signed-out apps get an anonymous pass; at most 200 per network address and hour (mobile networks put many
 * phones behind one address). */
async function anonPass(ip: string) {
  const h = Math.floor(Date.now() / 3600000);
  const n = +(await q(`insert into pass_issued (ip, hour, n) values ($1, $2, 1)
    on conflict (ip, hour) do update set n = pass_issued.n + 1 returning n`, [ip, h])).rows[0].n;
  if (n === 1 && Math.random() < 0.05) await q('delete from pass_issued where hour < $1', [h - 48]);
  if (n > 200) throw 'Too many requests. Please try again later.';
  return makePass('a:' + randomUUID());
}
const ipOf = (h: string | undefined) => (h || '').split(',')[0].trim() || 'unknown';

// ---------------------------------------------------------------- HTTP
const app = new Hono();
// Web origins allowed to call the API from a browser (compared without case: GitHub user names have capitals,
// browsers send them in lower case). Phones don't send an Origin, so this only affects the web app.
// ALLOWED_ORIGINS is required (neon.ts): with it empty, no web site may call the API from a browser.
const origins = String(process.env.ALLOWED_ORIGINS || '').toLowerCase().split(/[\s,]+/).filter(Boolean)
  .map((o) => o.replace(/\/+$/, ''));
app.use('*', cors({
  origin: (o) => (o && origins.includes(String(o).toLowerCase()) ? o : null),
  allowMethods: ['GET', 'POST', 'OPTIONS'],
  maxAge: 86400,
}));

// Messages we throw on purpose are strings and are shown to the user. Anything else (a database or code error) is
// logged on the server and the app only gets a generic message: no table names, SQL or stack traces leak out.
const fail = (e: unknown) => {
  if (typeof e === 'string') return { ok: false, error: e };
  console.error(e);
  return { ok: false, error: 'Something went wrong on the server. Please try again.' };
};
// anything unexpected still answers with JSON (and the CORS headers)
app.onError((e, c) => c.json(fail(e), 500));

// TomTom keys can be limited to some web sites ("domain whitelisting" in MyTomTom → Keys). A request from this
// server has no web site, so TomTom answered 403 "InvalidReferer". Send the web app's address as the Referer:
// TOMTOM_REFERER if set, else the first ALLOWED_ORIGINS entry (e.g. https://jeeva-udemy.github.io).
const ttHeaders = (): Record<string, string> => {
  const ref = String(process.env.TOMTOM_REFERER || origins[0] || '').trim();
  return ref ? { Referer: ref.replace(/\/*$/, '/'), Origin: ref.replace(/\/+$/, '') } : {};
};

// Open <BACKEND_URL>/tt-check in a browser to see whether the TomTom proxy works (the key itself is never shown).
app.get('/tt-check', async (c) => {
  const key = process.env.TOMTOM_KEY;
  if (!key) return c.json({ ok: false, keySet: false, error: 'TOMTOM_KEY is not set on the server. Add the GitHub secret TOMTOM_KEY, then run Actions → Deploy backend.' });
  const r = await fetch(`https://api.tomtom.com/routing/1/calculateRoute/12.9716,77.5946:12.9800,77.6000/json?key=${encodeURIComponent(key)}`, { headers: ttHeaders() });
  let detail = '';
  if (!r.ok) { try { detail = (await r.text()).slice(0, 300); } catch { /* ignore */ } }
  return c.json({ ok: r.ok, keySet: true, keyLength: key.length, referer: ttHeaders().Referer || '', tomtomStatus: r.status, detail });
});

app.get('/tt/*', async (c) => {
  const key = process.env.TOMTOM_KEY;
  if (!key) return c.json({ ok: false, error: 'TomTom is not set up.' }, 404);
  const path = c.req.path.replace(/^\/tt\//, '');
  if (!TT_PATHS.some((p) => p.test(path))) return c.json({ ok: false, error: 'Not allowed.' }, 403);
  const u = new URL(c.req.url);
  const whom = passWho(u.searchParams.get('p'));
  if (!whom) return c.json({ ok: false, error: 'Please update the app (the map pass is missing or expired).' }, 401);
  if (await ttLimited(whom)) return c.json({ ok: false, error: 'Too many requests.' }, 429);
  u.searchParams.delete('key');
  u.searchParams.delete('p');
  u.searchParams.set('key', key);
  const r = await fetch(`https://api.tomtom.com/${path}?${u.searchParams.toString()}`, { headers: ttHeaders() });
  const tile = path.startsWith('map/') || path.startsWith('traffic/');
  return new Response(r.body, {
    status: r.status,
    headers: {
      'Content-Type': r.headers.get('content-type') || 'application/octet-stream',
      'Cache-Control': r.ok ? (tile ? 'public, max-age=86400' : 'public, max-age=60') : 'no-store',
    },
  });
});

// ---------------------------------------------------------------- Google map (admins only; the key never leaves the server)
// Google sells its map as pictures (Map Tiles API). Every picture counts, so only admins get it and there is a daily
// limit of our own. Nothing is stored here: Google's terms don't allow keeping its map, only passing it on.
const GM_KINDS = ['map', 'dark', 'terrain', 'sat', 'hyb'];
const GM_DARK = [
  { elementType: 'geometry', stylers: [{ color: '#242f3e' }] },
  { elementType: 'labels.text.stroke', stylers: [{ color: '#242f3e' }] },
  { elementType: 'labels.text.fill', stylers: [{ color: '#a3b1c2' }] },
  { featureType: 'administrative.locality', elementType: 'labels.text.fill', stylers: [{ color: '#e3c08f' }] },
  { featureType: 'poi', elementType: 'labels.text.fill', stylers: [{ color: '#c9a878' }] },
  { featureType: 'poi.park', elementType: 'geometry', stylers: [{ color: '#263c3f' }] },
  { featureType: 'road', elementType: 'geometry', stylers: [{ color: '#38414e' }] },
  { featureType: 'road', elementType: 'geometry.stroke', stylers: [{ color: '#212a37' }] },
  { featureType: 'road', elementType: 'labels.text.fill', stylers: [{ color: '#b4bdca' }] },
  { featureType: 'road.highway', elementType: 'geometry', stylers: [{ color: '#746855' }] },
  { featureType: 'transit', elementType: 'geometry', stylers: [{ color: '#2f3948' }] },
  { featureType: 'water', elementType: 'geometry', stylers: [{ color: '#17263c' }] },
];
const gmKey = () => String(process.env.GOOGLE_MAPS_KEY || '').trim();
const gmMax = () => { const n = Math.floor(num(process.env.GOOGLE_TILES_PER_DAY)); return n > 0 ? n : 3000; };

/** What Google answered, as something the admin can act on. */
function gmWhy(status: number, msg: string, api = 'Map Tiles API') {
  const m = msg.toLowerCase();
  if (m.includes('billing')) return 'Google needs billing on this project: Google Cloud → Billing → link a billing account.';
  if (m.includes('has not been used') || m.includes('is disabled')) return `The ${api} is not switched on: Google Cloud → APIs & Services → Library → ${api} → Enable, then wait 5 minutes.`;
  if (m.includes('api key not valid') || m.includes('api_key_invalid')) return 'Google does not know this key. Check the GOOGLE_MAPS_KEY secret and deploy the backend again.';
  if (m.includes('referer') || m.includes('ip address') || m.includes('android client') || m.includes('ios client')) return 'The key has an application restriction. Set it to “None” (the key is used by the server) and keep the API restriction.';
  if (m.includes('are blocked')) return `The key is not allowed to use the ${api}: edit the key → API restrictions → tick ${api}.`;
  if (status === 429) return 'The Google quota is used up for now.';
  return `Google answered ${status}${msg ? ': ' + msg.replace(/\d{6,}/g, '…').slice(0, 200) : ''}`;
}

// A map type needs a session token from Google (valid for about two weeks), shared by all admins of this instance.
type GmSession = { id: string; exp: number };
const gmSessions = new Map<string, { t: number; p: Promise<GmSession> }>();
async function gmNewSession(kind: string, traffic: boolean): Promise<GmSession> {
  const roadmap = kind === 'map' || kind === 'dark';
  const layers = [...(kind === 'terrain' || kind === 'hyb' ? ['layerRoadmap'] : []), ...(traffic ? ['layerTraffic'] : [])];
  const r = await fetch('https://tile.googleapis.com/v1/createSession?key=' + encodeURIComponent(gmKey()), {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      mapType: roadmap ? 'roadmap' : kind === 'terrain' ? 'terrain' : 'satellite',
      language: 'en-IN',
      region: 'IN',
      scale: 'scaleFactor2x', // sharp on phone screens, for the same number of pictures
      highDpi: true,
      ...(layers.length ? { layerTypes: layers } : {}),
      ...(kind === 'dark' ? { styles: GM_DARK } : {}),
    }),
  });
  const j = (await r.json().catch(() => ({}))) as { session?: string; expiry?: string; error?: { message?: string } };
  if (r.ok && j.session) return { id: j.session, exp: (+(j.expiry || 0) || Date.now() / 1000 + 86400) * 1000 };
  // a map without traffic is better than no map
  if (traffic && r.status === 400 && !/api key/i.test(j.error?.message || '')) return gmNewSession(kind, false);
  throw gmWhy(r.status, j.error?.message || '');
}
async function gmSession(kind: string, traffic: boolean) {
  const k = kind + (traffic ? '+t' : '');
  for (let i = 0; i < 2; i++) {
    let e = gmSessions.get(k);
    if (!e) {
      e = { t: Date.now(), p: gmNewSession(kind, traffic) };
      gmSessions.set(k, e);
      const mine = e;
      // a refusal is remembered for 15 s, so a map full of tiles doesn't ask Google again for each one
      e.p.catch(() => setTimeout(() => { if (gmSessions.get(k) === mine) gmSessions.delete(k); }, 15000).unref?.());
    }
    const s = await e.p;
    if (s.exp - Date.now() > 3600e3) return s.id;
    gmSessions.delete(k);
  }
  throw 'Google gave no map session.';
}

/** Counts one Google request of a kind ('google' = a map picture) for all admins together. False when its limit of
 * the last 24 hours is reached. */
async function gmCount(who = 'google', max = gmMax()) {
  const m = Math.floor(Date.now() / 60000);
  const { rows } = await q(`with c as (insert into tt_usage (who, minute, n) values ($2, $1, 1)
      on conflict (who, minute) do update set n = tt_usage.n + 1 returning n)
    select (select n from c) + coalesce((select sum(n) from tt_usage where who = $2 and minute > $1 - 1440 and minute <> $1), 0) as used`, [m, who]);
  return +rows[0].used <= max;
}
const gmUsed = async () => +(await q(`select coalesce(sum(n), 0) as used from tt_usage where who = 'google' and minute > $1`,
  [Math.floor(Date.now() / 60000) - 1440])).rows[0].used;

/** Why this request may not use the Google map; null = it may. */
function gmRefuse(pass: string | undefined): { status: 401 | 403 | 404; error: string } | null {
  const whom = passWho(pass);
  if (!whom) return { status: 401, error: 'The map pass is missing or expired.' };
  // checked on every request, so someone removed from ADMIN_EMAILS loses it at once
  if (!whom.startsWith('u:') || !ADMINS().includes(whom.slice(2))) return { status: 403, error: 'The Google map is for admins only.' };
  if (!gmKey()) return { status: 404, error: 'There is no Google key on the server. Add the GitHub secret GOOGLE_MAPS_KEY, then run Deploy backend.' };
  return null;
}
const gmLimitMsg = () => `The app's own limit of ${gmMax()} Google map pictures in 24 hours is reached.`;

// Open <BACKEND_URL>/gm-check in a browser to see whether the Google key works (the key itself is never shown).
app.get('/gm-check', async (c) => {
  if (!gmKey()) return c.json({ ok: false, keySet: false, error: 'GOOGLE_MAPS_KEY is not set on the server. Add the GitHub secret GOOGLE_MAPS_KEY, then run Actions → Deploy backend.' });
  try {
    await gmSession('map', false);
    return c.json({ ok: true, keySet: true, message: 'The Google map works.', usedIn24Hours: await gmUsed(), limitIn24Hours: gmMax() });
  } catch (e) {
    return c.json({ keySet: true, ...fail(e) });
  }
});

// The app asks this once before it shows the Google map.
app.get('/gm/check', async (c) => {
  const no = gmRefuse(c.req.query('p'));
  if (no) return c.json({ ok: false, error: no.error }, no.status);
  try {
    if (await gmUsed() >= gmMax()) return c.json({ ok: false, error: gmLimitMsg() }, 429);
    await gmSession('map', false);
    return c.json({ ok: true });
  } catch (e) {
    return c.json(fail(e), 502);
  }
});

// The copyright line Google wants on screen for what the map shows (not billed).
app.get('/gm/view', async (c) => {
  const no = gmRefuse(c.req.query('p'));
  if (no) return c.json({ ok: false, error: no.error }, no.status);
  const kind = str(c.req.query('kind'), 10), v = ['north', 'south', 'east', 'west', 'zoom'].map((k) => num(c.req.query(k)));
  if (!GM_KINDS.includes(kind) || v.some((x) => !Number.isFinite(x))) return c.json({ ok: false, error: 'Bad request.' }, 400);
  try {
    if (await gmUsed() >= gmMax()) return c.json({ ok: false, error: gmLimitMsg() }, 429);
    const s = await gmSession(kind, c.req.query('t') === '1');
    const r = await fetch(`https://tile.googleapis.com/tile/v1/viewport?session=${encodeURIComponent(s)}&key=${encodeURIComponent(gmKey())}`
      + `&zoom=${Math.min(22, Math.max(0, Math.round(v[4])))}&north=${v[0]}&south=${v[1]}&east=${v[2]}&west=${v[3]}`);
    const j = (await r.json().catch(() => ({}))) as { copyright?: string; error?: { message?: string } };
    if (!r.ok) throw gmWhy(r.status, j.error?.message || '');
    return c.json({ ok: true, copyright: str(j.copyright, 300) });
  } catch (e) {
    return c.json(fail(e), 502);
  }
});

app.get('/gm/tile/:kind/:z/:x/:y', async (c) => {
  const no = gmRefuse(c.req.query('p'));
  if (no) return c.json({ ok: false, error: no.error }, no.status);
  const { kind, z, x, y } = c.req.param();
  const n = 2 ** +z;
  if (!GM_KINDS.includes(kind) || ![z, x, y].every((v) => /^\d{1,8}$/.test(v)) || +z > 22 || +x >= n || +y >= n) {
    return c.json({ ok: false, error: 'Bad request.' }, 400);
  }
  const traffic = c.req.query('t') === '1';
  try {
    const s = await gmSession(kind, traffic);
    if (!await gmCount()) return c.json({ ok: false, error: gmLimitMsg() }, 429);
    const etag = c.req.header('if-none-match');
    const r = await fetch(`https://tile.googleapis.com/v1/2dtiles/${+z}/${+x}/${+y}?session=${encodeURIComponent(s)}&key=${encodeURIComponent(gmKey())}`,
      { headers: etag ? { 'If-None-Match': etag } : {} });
    // the session ended early: the next picture gets a new one
    if (r.status === 400 || r.status === 401 || r.status === 403) gmSessions.delete(kind + (traffic ? '+t' : ''));
    const h: Record<string, string> = {
      // how long a phone may keep it is Google's decision
      'Cache-Control': (r.ok || r.status === 304) && r.headers.get('cache-control') || 'no-store',
    };
    for (const k of ['etag', 'expires', 'content-type']) { const v = r.headers.get(k); if (v) h[k] = v; }
    if (!r.ok && r.status !== 304) return c.json({ ok: false, error: 'Google answered ' + r.status }, r.status === 404 ? 404 : 502, { 'Cache-Control': 'no-store' });
    return new Response(r.status === 304 ? null : r.body, { status: r.status, headers: h });
  } catch (e) {
    return c.json(fail(e), 502);
  }
});

// ---- Google search, place details and routes (admins, while the Google map is on) ----
// Passed on to the app and shown there; nothing is written to the database (Google's terms). The limits per 24 hours
// (all admins together) stay inside Google's free monthly use at India rates.
const GM_DATA = {
  suggest: { max: 2000, what: 'search suggestions' },
  place: { max: 200, what: 'place details' },
  photo: { max: 200, what: 'photos' },
  route: { max: 1000, what: 'routes' },
  bike: { max: 200, what: 'two-wheeler routes' },
};
/** One counted Google data request; throws a message for the admin. */
async function gmData(kind: keyof typeof GM_DATA, api: string, url: string, init: { method?: string; fields?: string; body?: unknown } = {}) {
  const { max, what } = GM_DATA[kind];
  if (!await gmCount('g:' + kind, max)) throw `The app's own limit of ${max} Google ${what} in 24 hours is reached.`;
  const r = await fetch(url, {
    method: init.method || 'GET',
    headers: {
      'X-Goog-Api-Key': gmKey(),
      ...(init.fields ? { 'X-Goog-FieldMask': init.fields } : {}),
      ...(init.body ? { 'Content-Type': 'application/json' } : {}),
    },
    body: init.body ? JSON.stringify(init.body) : undefined,
    signal: AbortSignal.timeout(12000),
  });
  const j = (await r.json().catch(() => ({}))) as any;
  if (!r.ok) throw gmWhy(r.status, String(j?.error?.message || ''), api);
  return j;
}
/** "15.5,73.7" → Google's point; null when it isn't one. */
function gmPoint(s: unknown) {
  const [a, o, more] = str(s, 60).split(',').map(num);
  return Number.isFinite(a) && Number.isFinite(o) && more === undefined && Math.abs(a) <= 90 && Math.abs(o) <= 180 ? { latitude: a, longitude: o } : null;
}
const PLACES = 'Places API (New)', ROUTES = 'Routes API';
const GM_FIELDS = ['id', 'displayName', 'formattedAddress', 'location', 'primaryTypeDisplayName', 'rating', 'userRatingCount',
  'regularOpeningHours', 'nationalPhoneNumber', 'websiteUri', 'googleMapsUri', 'photos'];
const gmPlaceOut = (p: any) => ({
  id: str(p.id, 300), name: str(p.displayName?.text, 200), address: str(p.formattedAddress, 300),
  lat: p.location?.latitude, lng: p.location?.longitude, type: str(p.primaryTypeDisplayName?.text, 80),
  rating: p.rating || 0, count: p.userRatingCount || 0,
  open: p.regularOpeningHours?.openNow ?? null, hours: (p.regularOpeningHours?.weekdayDescriptions || []).slice(0, 7),
  phone: str(p.nationalPhoneNumber, 40), web: str(p.websiteUri, 500), url: str(p.googleMapsUri, 500),
  photos: (p.photos || []).slice(0, 4).map((x: any) => ({
    n: str(x.name, 600), by: str(x.authorAttributions?.[0]?.displayName, 100), url: str(x.googleMapsUri, 500) })),
});

/** A data request of an admin: checks the pass, answers JSON, and never lets anything keep the answer. */
const gmJson = (path: string, f: (p: (k: string) => string) => Promise<Record<string, unknown>>) => app.get(path, async (c) => {
  c.header('Cache-Control', 'no-store');
  const no = gmRefuse(c.req.query('p'));
  if (no) return c.json({ ok: false, error: no.error }, no.status);
  try {
    return c.json({ ok: true, ...(await f((k) => c.req.query(k) ?? '')) });
  } catch (e) {
    return c.json(fail(e), 502);
  }
});

// search as you type; s = one id per search, so Google bills the typing and the place opened after it together
gmJson('/gm/suggest', async (p) => {
  const input = str(p('q'), 100).trim(), at = gmPoint(p('at'));
  if (input.length < 2) return { list: [] };
  const j = await gmData('suggest', PLACES, 'https://places.googleapis.com/v1/places:autocomplete', {
    method: 'POST',
    body: {
      input, languageCode: 'en', regionCode: 'in',
      ...(at ? { locationBias: { circle: { center: at, radius: 50000 } } } : {}),
      ...(/^[\w-]{8,36}$/.test(p('s')) ? { sessionToken: p('s') } : {}),
    },
  });
  return {
    list: (j.suggestions || []).map((x: any) => x.placePrediction).filter(Boolean).slice(0, 5).map((x: any) => ({
      id: str(x.placeId, 300), n: str(x.structuredFormat?.mainText?.text || x.text?.text, 200), sub: str(x.structuredFormat?.secondaryText?.text, 200) })),
  };
});

// one place: by its id (picked from the suggestions), or the one with this name near a point (a place of the trip)
gmJson('/gm/place', async (p) => {
  const id = p('id');
  if (id) {
    if (!/^[\w-]{10,300}$/.test(id)) throw 'Bad request.';
    const s = /^[\w-]{8,36}$/.test(p('s')) ? '&sessionToken=' + p('s') : '';
    return { place: gmPlaceOut(await gmData('place', PLACES, `https://places.googleapis.com/v1/places/${id}?languageCode=en${s}`, { fields: GM_FIELDS.join(',') })) };
  }
  const name = str(p('q'), 150).trim(), at = gmPoint(p('at'));
  if (!name || !at) throw 'Bad request.';
  const j = await gmData('place', PLACES, 'https://places.googleapis.com/v1/places:searchText', {
    method: 'POST',
    fields: GM_FIELDS.map((f) => 'places.' + f).join(','),
    body: { textQuery: name, languageCode: 'en', pageSize: 1, locationBias: { circle: { center: at, radius: 3000 } } },
  });
  const x = j.places?.[0];
  // something with a similar name far away is not this place
  if (!x?.location || hav(at.latitude, at.longitude, x.location.latitude, x.location.longitude) > 5) return { place: null };
  return { place: gmPlaceOut(x) };
});

// a photo: Google gives a short-lived address for it
app.get('/gm/photo', async (c) => {
  c.header('Cache-Control', 'no-store');
  const no = gmRefuse(c.req.query('p'));
  if (no) return c.json({ ok: false, error: no.error }, no.status);
  const n = str(c.req.query('n'), 600), w = Math.min(1200, Math.max(100, Math.round(num(c.req.query('w'))) || 600));
  if (!/^places\/[\w-]+\/photos\/[\w-]+$/.test(n)) return c.json({ ok: false, error: 'Bad request.' }, 400);
  try {
    const j = await gmData('photo', PLACES, `https://places.googleapis.com/v1/${n}/media?maxWidthPx=${w}&skipHttpRedirect=true`);
    if (!/^https:\/\//.test(String(j.photoUri))) throw 'Google gave no photo.';
    return c.redirect(j.photoUri, 302);
  } catch (e) {
    return c.json(fail(e), 502);
  }
});

// up to 3 routes with live traffic, to look at on the Google map
gmJson('/gm/routes', async (p) => {
  const from = gmPoint(p('from')), to = gmPoint(p('to')), bike = p('m') === 'bike';
  const via = p('via').split(';').filter(Boolean).slice(0, 5).map(gmPoint), avoid = p('avoid').split(',');
  if (!from || !to || via.some((v) => !v)) throw 'Bad request.';
  const at = (v: unknown) => ({ location: { latLng: v } });
  const j = await gmData(bike ? 'bike' : 'route', ROUTES, 'https://routes.googleapis.com/directions/v2:computeRoutes', {
    method: 'POST',
    fields: 'routes.duration,routes.staticDuration,routes.distanceMeters,routes.description,routes.warnings,routes.polyline.geoJsonLinestring',
    body: {
      origin: at(from), destination: at(to), intermediates: via.map(at),
      travelMode: bike ? 'TWO_WHEELER' : 'DRIVE', routingPreference: 'TRAFFIC_AWARE',
      computeAlternativeRoutes: !via.length, // (Google gives no alternatives with stops)
      routeModifiers: { avoidTolls: avoid.includes('toll'), avoidHighways: avoid.includes('motorway'), avoidFerries: avoid.includes('ferry') },
      polylineQuality: 'HIGH_QUALITY', polylineEncoding: 'GEO_JSON_LINESTRING', languageCode: 'en-IN', units: 'METRIC',
    },
  });
  const min = (v: unknown) => (parseFloat(String(v)) || 0) / 60; // "5040s"
  return {
    routes: (j.routes || []).slice(0, 4).map((r: any) => ({
      min: r2(min(r.duration)), free: r2(min(r.staticDuration)), km: r2((r.distanceMeters || 0) / 1000), via: str(r.description, 120),
      warn: (r.warnings || []).slice(0, 4).map((w: unknown) => str(w, 250)),
      pts: (r.polyline?.geoJsonLinestring?.coordinates || []).map((q: number[]) => [q[1], q[0]]) })),
  };
});

app.get('/', async (c) => {
  const p = (k: string) => c.req.query(k) ?? '';
  try {
    switch (p('action') || 'places') {
      case 'names': return c.json(await names());
      case 'seasonal': return c.json({ ok: true, places: (await infoAll()).filter((x) => x[4]).slice(0, 500).map(infoObj) });
      case 'fees': {
        const lat = num(p('lat')), lng = num(p('lng')), km = Math.min(100000, num(p('r')) || 30000) / 1000;
        if (!Number.isFinite(lat) || !Number.isFinite(lng)) return c.json({ ok: false, error: 'Bad location.' });
        return c.json({ ok: true, fees: (await infoAll()).filter((x) => hav(lat, lng, +x[1], +x[2]) <= km).map(infoObj) });
      }
      case 'near': return c.json(await near(num(p('lat')), num(p('lng')), Math.min(50000, num(p('r')) || 10000), str(p('q'), 80)));
      case 'appPass': return c.json({ ok: true, ...(await anonPass(ipOf(c.req.header('x-forwarded-for')))) });
      case 'cache': {
        const r = (await q('select updated, json from place_cache where key=$1', [str(p('k'), 80)])).rows[0];
        return c.json(r ? { ok: true, t: new Date(r.updated).getTime(), list: r.json } : { ok: true, miss: true });
      }
      case 'media': { // short-lived link to a photo / video in Neon storage
        const k = str(p('k'), 300);
        if (!/^(requests|support)\/[\w.-]+\/[\w.-]+$/.test(k)) return c.json({ ok: false, error: 'Bad file.' }, 400);
        if (!(await mayView(k, passWho(p('a'))))) return c.json({ ok: false, error: 'Not allowed.' }, 403);
        const url = await getSignedUrl(storage(), new GetObjectCommand({ Bucket: BUCKET, Key: k }), { expiresIn: 3600 });
        return c.redirect(url, 302);
      }
      case 'places': return c.json(await communityPlaces());
      case 'picks': return c.json(await picks(str(p('q'), 80), num(p('lat')), num(p('lng'))));
      case 'hazards': return c.json(await hazardsNear(num(p('lat')), num(p('lng')), num(p('r')) || 30000));
      case 'templates': {
        const { rows } = await q(`select id, title, dest, lat, lng, days, about, trip from trip_templates where active order by created desc limit 100`);
        return c.json({ ok: true, templates: rows });
      }
      case 'reviews': return c.json(await reviewsOf(str(p('n'), 120), num(p('lat')), num(p('lng'))));
      case 'services': return c.json(await servicesNear(num(p('lat')), num(p('lng')), num(p('r')) || 60000));
      case 'ratings': return c.json(await ratingsNear(num(p('lat')), num(p('lng')), num(p('r')) || 20000));
      case 'leaders': {
        const { rows } = await q(`select * from (${POINTS_SQL}) x where points > 0 order by points desc limit 10`);
        return c.json({ ok: true, leaders: rows.map((r) => ({ who: maskEmail(r.email), points: r.points, badge: badgeOf(r.points) })) });
      }
      case 'live': { // the public live-trip link (no sign-in): only what the sharer chose to show
        const r = (await q(`select name, dest, dlat, dlng, lat, lng, heading as h, speed as spd, eta_min as eta,
            (extract(epoch from at) * 1000)::bigint as at, active and expires > now() as live_on from live_shares where token=$1`, [str(p('t'), 80)])).rows[0];
        if (!r) return c.json({ ok: false, error: 'Not found.' });
        if (!r.live_on) return c.json({ ok: true, ended: true, name: r.name, dest: r.dest });
        return c.json({ ok: true, ...r, at: Number(r.at) || 0, live_on: undefined });
      }
      default: return c.json({ ok: true });
    }
  } catch (e) {
    return c.json(fail(e));
  }
});

/** Photos of approved places are public. Anything else (a suggestion still under review, a support screenshot)
 * only for the person who sent it and for admins, who show it with their app pass (&a=). */
async function mayView(key: string, whom: string) {
  const m = JSON.stringify([{ id: 'n:' + key }]);
  if ((await q('select 1 from places where coalesce(active,true) and media @> $1::jsonb limit 1', [m])).rowCount) return true;
  if (!whom.startsWith('u:')) return false;
  const email = whom.slice(2);
  if (ADMINS().includes(email)) return true;
  const tbl = key.startsWith('support/') ? 'support' : 'requests';
  return !!(await q(`select 1 from ${tbl} where email=$1 and media @> $2::jsonb limit 1`, [email, m])).rowCount;
}

// Razorpay calls this when a payment link is paid (Dashboard → Webhooks → <BACKEND_URL>/rzp-webhook, event
// payment_link.paid, secret = RAZORPAY_WEBHOOK_SECRET). The signature is checked on the exact body bytes.
app.post('/rzp-webhook', async (c) => {
  const sec = process.env.RAZORPAY_WEBHOOK_SECRET;
  if (!sec) return c.json({ ok: false }, 404);
  const raw = await c.req.text();
  const want = Buffer.from(createHmac('sha256', sec).update(raw).digest('hex'));
  const got = Buffer.from(str(c.req.header('x-razorpay-signature'), 200));
  if (want.length !== got.length || !timingSafeEqual(want, got)) return c.json({ ok: false }, 401);
  let ev: Record<string, any>;
  try { ev = JSON.parse(raw); } catch { return c.json({ ok: false }, 400); }
  if (ev.event === 'order.paid') {
    const order = str(ev.payload?.order?.entity?.id, 60), pay = str(ev.payload?.payment?.entity?.id, 60);
    if (order) await markPaid(order, pay);
  } else if (ev.event === 'payment_link.paid') { // older payment links
    const link = str(ev.payload?.payment_link?.entity?.id, 60), pay = str(ev.payload?.payment?.entity?.id, 60);
    if (link) await markPaid(link, pay);
  }
  return c.json({ ok: true }); // other events: nothing to do
});

// ---- Razorpay Standard Checkout page (opened by the app's "Subscribe" button) ----
const jsv = (v: unknown) => JSON.stringify(v).replace(/</g, '\\u003c');
function payPage(o: { token: string; key: string; order: string; amount: number; days: number; email: string; paid: boolean }) {
  return `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Subscribe · Tour Guide</title><meta name="robots" content="noindex">
<script src="https://checkout.razorpay.com/v1/checkout.js"></script>
<style>body{margin:0;font-family:system-ui,sans-serif;background:#f4f7f5;color:#1d2a22;display:flex;min-height:100vh;align-items:center;justify-content:center}
.c{background:#fff;border-radius:18px;box-shadow:0 4px 18px #0002;padding:26px 22px;max-width:360px;width:calc(100% - 40px);text-align:center}
h1{font-size:20px;margin:0 0 6px}.p{font-size:34px;font-weight:800;margin:14px 0 2px}.m{color:#5d6a61;font-size:14px}
button{margin-top:18px;width:100%;padding:14px;border:0;border-radius:12px;background:#0f7b4f;color:#fff;font-size:16px;font-weight:700;cursor:pointer}
button:disabled{opacity:.6}#s{margin-top:14px;font-size:14px;min-height:20px}.ok{color:#0f7b4f;font-weight:700}.er{color:#c5362b}</style></head>
<body><div class="c"><h1>Trip video subscription</h1><div class="m">${o.email.replace(/[<>&"]/g, '')}</div>
<div class="p">₹${o.amount}</div><div class="m">${o.days} days of unlimited trip videos · does not renew by itself</div>
<button id="b">Pay ₹${o.amount}</button><div id="s"></div></div>
<script>
const T=${jsv(o.token)},b=document.getElementById('b'),s=document.getElementById('s');
function say(t,c){s.className=c||'';s.textContent=t}
function done(){b.style.display='none';say('Payment received. Your subscription is active. Go back to the Tour Guide app.','ok');try{window.close()}catch(e){}}
${o.paid ? 'done();' : ''}
const rzp=new Razorpay({key:${jsv(o.key)},amount:${o.amount * 100},currency:'INR',name:'Tour Guide',
description:${jsv(o.days + ' days of trip videos')},order_id:${jsv(o.order)},prefill:{email:${jsv(o.email)}},
notes:{app:'tour-guide-video'},theme:{color:'#0f7b4f'},
modal:{ondismiss:function(){if(!b.disabled)say('Payment not finished. Tap Pay to try again.')}},
handler:async function(r){b.disabled=true;say('Checking the payment…');
try{const x=await fetch(new URL('verify',location.href),{method:'POST',headers:{'Content-Type':'text/plain'},
body:JSON.stringify({t:T,razorpay_payment_id:r.razorpay_payment_id,razorpay_order_id:r.razorpay_order_id,razorpay_signature:r.razorpay_signature})});
const j=await x.json();if(j.ok)done();else{b.disabled=false;say(j.error||'Could not check the payment.','er')}}
catch(e){b.disabled=false;say('Could not reach the server. If money was taken, your subscription will start within a few minutes.','er')}}});
rzp.on('payment.failed',function(r){say('Payment failed: '+((r.error&&r.error.description)||'please try again')+'.','er')});
b.onclick=function(){say('');rzp.open()};
${o.paid ? '' : 'rzp.open();'}
</script></body></html>`;
}

app.get('/pay/:token', async (c) => {
  const f = unseal(c.req.param('token'), 'rzp');
  if (!f || !payOn()) return c.text('This payment link has expired. Go back to the app and tap Subscribe again.', 404);
  const [, email, , order] = f;
  const r = (await q('select amount, days, status from video_payments where id=$1 and email=$2', [order, email])).rows[0];
  if (!r) return c.text('This payment link is not valid.', 404);
  c.header('Cache-Control', 'no-store');
  return c.html(payPage({ token: c.req.param('token'), key: String(process.env.RAZORPAY_KEY_ID), order, amount: +r.amount,
    days: +r.days, email, paid: r.status === 'paid' }));
});

// Checkout's handler sends the payment here. The signature is checked against the order_id stored on the server
// (from the signed token), never the one the browser sends.
app.post('/pay/verify', async (c) => {
  try {
    const b = JSON.parse((await c.req.text()) || '{}');
    const f = unseal(b.t, 'rzp');
    if (!f) throw 'This payment page has expired. Your subscription will start within a few minutes if you paid.';
    const [, email, , order] = f;
    const pay = str(b.razorpay_payment_id, 60);
    const want = Buffer.from(createHmac('sha256', String(process.env.RAZORPAY_KEY_SECRET || '')).update(order + '|' + pay).digest('hex'));
    const got = Buffer.from(str(b.razorpay_signature, 200));
    if (!pay || want.length !== got.length || !timingSafeEqual(want, got)) throw 'The payment could not be verified.';
    const row = (await q('select status from video_payments where id=$1 and email=$2', [order, email])).rows[0];
    if (!row) throw 'This payment is not known.';
    if (row.status !== 'paid') await markPaid(order, pay);
    return c.json({ ok: true });
  } catch (e) {
    return c.json(fail(e));
  }
});

// the page behind a "share live trip" link: a map with the person's position and ETA, refreshed every 15 s
app.get('/live/:token', (c) => {
  const t = str(c.req.param('token'), 80);
  if (!/^[a-f0-9]{32,80}$/.test(t)) return c.text('This link is not valid.', 404);
  return c.html(livePage(t));
});

app.post('/', async (c) => {
  try {
    const b = JSON.parse((await c.req.text()) || '{}');
    if (b.action === 'crash') return c.json(await crash(b, ipOf(c.req.header('x-forwarded-for'))));
    return c.json(await post(b));
  } catch (e) {
    return c.json(fail(e));
  }
});

export default app;
