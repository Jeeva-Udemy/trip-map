// Runs the migrations and the security-critical SQL of functions/api.ts against an in-memory Postgres (PGlite).
// The SQL is read from api.ts itself, so these tests check the exact statements the server runs.
// npm test
import { PGlite } from '@electric-sql/pglite';
import { pg_trgm } from '@electric-sql/pglite/contrib/pg_trgm';
import { postgis } from '@electric-sql/pglite-postgis';
import { readFileSync, readdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { beforeAll, describe, expect, test } from 'vitest';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const src = readFileSync(join(root, 'functions', 'api.ts'), 'utf8');
/** The first `...` SQL string after [start] in api.ts. */
const sqlAfter = (start) => {
  const i = src.indexOf(start);
  if (i < 0) throw new Error('not found in api.ts: ' + start);
  const a = src.indexOf('`', i), b = src.indexOf('`', a + 1);
  return src.slice(a + 1, b);
};

let db;
const q = (s, p = []) => db.query(s, p);

beforeAll(async () => {
  // the same extensions as on Neon (sql/009_spatial_search.sql): PostGIS for the location index, pg_trgm for name search
  db = new PGlite({ extensions: { postgis, pg_trgm } });
  const files = readdirSync(join(root, 'sql')).filter((f) => f.endsWith('.sql')).sort();
  for (let i = 0; i < 2; i++) for (const f of files) await db.exec(readFileSync(join(root, 'sql', f), 'utf8')); // twice: must be repeatable
}, 120000); // loading PostGIS into the in-memory database takes a while on a slow machine

describe('trip video counting', () => {
  const count = async (email, admin = false) => (await q(sqlAfter('async function countVideo'), [email, admin])).rows[0]?.kind || '';

  test('the free video can be used once', async () => {
    expect(await count('a@x')).toBe('free');
    expect(await count('a@x')).toBe('');
  });
  test('two videos started at the same time use the free one only once', async () => {
    const r = await Promise.all([count('race@x'), count('race@x')]);
    expect(r.sort()).toEqual(['', 'free']);
  });
  test('subscribers, free access and admins are not limited', async () => {
    await q(`insert into video_access (email, paid_until, free_used_at) values ('p@x', now() + interval '1 day', now())`);
    await q(`insert into video_access (email, comp, free_used_at) values ('c@x', true, now())`);
    expect(await count('p@x')).toBe('paid');
    expect(await count('c@x')).toBe('comp');
    expect(await count('admin@x', true)).toBe('comp');
    expect((await q(`select free_used_at from video_access where email='admin@x'`)).rows[0].free_used_at).toBeNull();
  });
  test('a paid link extends the subscription once, even when settled twice', async () => {
    await q(`insert into video_payments (id, email, amount, days) values ('plink_t','pay@x',99,30)`);
    const mark = sqlAfter('async function markPaid');
    expect((await q(mark, ['plink_t', 'pay_1'])).rows).toHaveLength(1);
    expect((await q(mark, ['plink_t', 'pay_1'])).rows).toHaveLength(0);
  });
});

describe('place candidates', () => {
  const ins = `insert into place_candidates (key, email, name, category, lat, lng, source) values ($1,$2,$3,$4,$5,$6,$7)
    on conflict (key, email) do nothing`;
  test('one person sending a place twice counts once; promotion moves it into place_db', async () => {
    for (const e of ['1@x', '2@x', '2@x', '3@x']) await q(ins, ['falls@1.000,2.000', e, 'Falls', 'nature', 1, 2, 'osm']);
    expect((await q(`select count(*)::int c from place_candidates where key='falls@1.000,2.000'`)).rows[0].c).toBe(3);
    const r = await q(sqlAfter('async function promote'), ['falls@1.000,2.000', 'Dtest', 'auto (3 users)']);
    expect(r.rows).toEqual([{ id: 'Dtest' }]);
    expect((await q(`select count(*)::int c from place_candidates where key='falls@1.000,2.000'`)).rows[0].c).toBe(0);
    expect((await q(sqlAfter('async function promote'), ['missing', 'Dx', 'a'])).rows.length).toBe(0);
  });
});

describe('private photos', () => {
  test('only approved places are public; owners see their own', async () => {
    await q(`insert into places (id, name, media, active) values ('P1','x','[{"id":"n:requests/R1/a.jpg","type":"image"}]', true)`);
    await q(`insert into requests (id, email, media) values ('R2','o@x','[{"id":"n:requests/R2/b.jpg","type":"image"}]')`);
    const m = (k) => JSON.stringify([{ id: 'n:' + k }]);
    const pub = (k) => q('select 1 from places where coalesce(active,true) and media @> $1::jsonb limit 1', [m(k)]);
    const own = (e, k) => q('select 1 from requests where email=$1 and media @> $2::jsonb limit 1', [e, m(k)]);
    expect((await pub('requests/R1/a.jpg')).rows.length).toBe(1);
    expect((await pub('requests/R2/b.jpg')).rows.length).toBe(0);
    expect((await own('o@x', 'requests/R2/b.jpg')).rows.length).toBe(1);
    expect((await own('z@x', 'requests/R2/b.jpg')).rows.length).toBe(0);
  });
});

describe('TomTom proxy counters', () => {
  test('counts per pass and minute', async () => {
    const sql = sqlAfter('async function ttLimited');
    expect((await q(sql, ['a:1', 5])).rows[0].n).toBe(1);
    expect((await q(sql, ['a:1', 5])).rows[0].n).toBe(2);
    expect((await q(sql, ['a:2', 5])).rows[0].n).toBe(1);
  });
});

describe('friends offline trail', () => {
  test('points sent later (after no signal) are stored once, and an old batch never replaces a newer location', async () => {
    const ins = sqlAfter("await q(`insert into friend_trail");
    const upd = sqlAfter('await q(`update friend_members set sharing=true');
    await q(`insert into friend_groups (code, name, owner) values ('TRAIL1', 'g', 'hill@x')`);
    await q(`insert into friend_members (code, email) values ('TRAIL1', 'hill@x')`);
    const now = Date.now();
    const pts = [0, 1, 2].map((k) => ({ t: now - (30 - k) * 60e3, lat: 11.4 + k / 100, lng: 76.7, acc: 10 }));
    await q(ins, ['hill@x', JSON.stringify(pts)]);
    await q(ins, ['hill@x', JSON.stringify(pts)]); // sent again (the answer was lost): no duplicates
    expect((await q(`select count(*)::int as n from friend_trail where email='hill@x'`)).rows[0].n).toBe(3);
    // newest location first, then the late batch: the location stays the newest one
    await q(upd, ['hill@x', 11.5, 76.8, 5, null, null, now]);
    await q(upd, ['hill@x', 11.42, 76.7, 10, null, null, pts[2].t]);
    expect((await q(`select lat from friend_members where email='hill@x'`)).rows[0].lat).toBe(11.5);
  });
});

describe('rentals, guides and gate passes', () => {
  const save = (id, kind, name, vehicles = []) => q(sqlAfter("case 'svSave'"), [id, kind, name, 'Goa', 15.5, 73.8, 30, 'Main road', '9840012345', '',
    '09:00', '20:00', '7', JSON.stringify(vehicles), '', '', '', 0, '', '', 'admin@x']);
  test('saving twice with the same id changes it and keeps its hidden state', async () => {
    await save('L1', 'rental', 'Goa Bikes', [{ t: 'scooter', n: 'Activa', r: '₹400 / day' }]);
    await q('update local_services set active=false where id=$1', ['L1']);
    await save('L1', 'rental', 'Goa Bikes & Cars', [{ t: 'car', n: 'Swift', r: '₹1500 / day' }]);
    const { rows } = await q('select name, active, vehicles from local_services');
    expect(rows).toEqual([{ name: 'Goa Bikes & Cars', active: false, vehicles: [{ t: 'car', n: 'Swift', r: '₹1500 / day' }] }]);
  });
  test('only the three kinds are accepted', async () => {
    await expect(save('L2', 'hotel', 'x')).rejects.toThrow();
  });
});

describe('places near a point (PostGIS)', () => {
  test('only the places within the distance, found through the location index', async () => {
    await q(`insert into place_db (id, name, region, lat, lng, active) values
      ('n1','Hogenakkal Falls','Dharmapuri',12.1199,77.7766,true),
      ('n2','Far Away',null,13.5,78.5,true),
      ('n3','No location',null,null,null,true),
      ('n4','Hidden',null,12.12,77.78,false)`);
    const near = sqlAfter('async function near');
    const names = (await q(near, [12.12, 77.78, 5000])).rows.map((r) => r.name);
    expect(names).toEqual(['Hogenakkal Falls']);
  });
  test('the admin name search uses the trigram index', async () => {
    await q('set enable_seqscan = off');
    const plan = (await q(`explain select id from place_db where lower(name || ' ' || coalesce(region, '')) like '%hogen%'`)).rows
      .map((r) => r['QUERY PLAN']).join('\n');
    await q('set enable_seqscan = on');
    expect(plan).toContain('place_db_name_trgm');
  });
});

describe('photos / videos of a live place (admin)', () => {
  test('removing one keeps the others; removing the last leaves an empty list', async () => {
    await q(`insert into places (id, name, lat, lng, media) values ('PM1', 'Falls', 12, 78,
      '[{"id":"n:requests/R1/a.jpg","type":"image"},{"id":"n:places/PM1/b.mp4","type":"video"}]')`);
    const rm = sqlAfter("case 'placeMediaRemove'");
    expect((await q(rm, ['PM1', 'n:places/PM1/b.mp4'])).rows[0].media).toEqual([{ id: 'n:requests/R1/a.jpg', type: 'image' }]);
    expect((await q(rm, ['PM1', 'n:requests/R1/a.jpg'])).rows[0].media).toEqual([]);
    expect((await q(rm, ['nope', 'x'])).rowCount).toBe(0);
  });
  test('adding appends to the list', async () => {
    await q(`insert into places (id, name, lat, lng) values ('PM2', 'Lake', 12, 78)`);
    const add = sqlAfter('async function placeAdd');
    const m = (await q(add, ['PM2', JSON.stringify([{ id: 'n:places/PM2/c.jpg', type: 'image' }])])).rows[0].media;
    expect(m.map((x) => x.id)).toEqual(['n:places/PM2/c.jpg']);
  });
});

describe('shops and buildings (map places)', () => {
  test('an approved suggestion goes onto the map, found nearby and by name; hidden ones are not', async () => {
    const ins = sqlAfter("rr.kind === 'building'");
    await q(ins, ['M1', 'Sri Balaji Medicals', 'pharmacy', '12 Main Rd, Harur', '9840012345', '', 12.05, 78.48, '[]', 'u@x', 'admin@x', 'R9']);
    await q(ins, ['M2', 'Old Shop', 'shop', '', '', '', 12.051, 78.481, '[]', 'u@x', 'admin@x', 'R10']);
    await q(`update map_places set active=false where id='M2'`);
    const near = (await q(sqlAfter('const MAP_NEAR ='), [12.05, 78.48, 1000])).rows.map((r) => r.name);
    expect(near).toEqual(['Sri Balaji Medicals']);
    const byName = (await q(sqlAfter('const MAP_BY_NAME ='), [12.3, 78.6, '%balaji%'])).rows.map((r) => r.name);
    expect(byName).toEqual(['Sri Balaji Medicals']);
    expect((await q(sqlAfter('const MAP_NEAR ='), [13.5, 80.2, 1000])).rows).toHaveLength(0);
  });
  test('a building suggestion keeps its address, phone and website', async () => {
    const ins = sqlAfter("if (x.kind === 'building')");
    await q(ins, ['RB1', 'u@x', 'Kumar Clinic', 'clinic', '', 12, 78, 'Bus stand road', '04346 222333', 'https://kumar.example']);
    const r = (await q(`select kind, status, address, phone, website from requests where id='RB1'`)).rows[0];
    expect(r).toEqual({ kind: 'building', status: 'uploading', address: 'Bus stand road', phone: '04346 222333', website: 'https://kumar.example' });
  });
});

describe('admin: update and delete live places', () => {
  test('a tourist spot is changed and deleted', async () => {
    await q(`insert into places (id, name, category, lat, lng, media, active) values ('PU1', 'Old name', 'lake', 12, 78, '[]', true)`);
    const upd = sqlAfter("case 'placeUpdate'");
    expect((await q(upd, ['PU1', 'New name', 'dam', 'Nice', 12.5, 78.5, 'Free', 'public', 'winter', 'morning', 'Go early'])).rowCount).toBe(1);
    const r = (await q(`select name, category, lat, fee, season, geog is not null g from places where id='PU1'`)).rows[0];
    expect(r).toEqual({ name: 'New name', category: 'dam', lat: 12.5, fee: 'Free', season: 'winter', g: true });
    expect((await q(sqlAfter("case 'placeDelete'"), ['PU1'])).rows).toHaveLength(1);
    expect((await q(`select 1 from places where id='PU1'`)).rows).toHaveLength(0);
  });
  test('a shop / building is changed and deleted', async () => {
    await q(`insert into map_places (id, name, lat, lng) values ('MU1', 'Shop', 12, 78)`);
    const upd = sqlAfter("case 'mapPlaceUpdate'");
    expect((await q(upd, ['MU1', 'Shop 2', 'shop', 'Main Rd', '9840012345', '', 12.01, 78.01])).rowCount).toBe(1);
    expect((await q(`select name, address from map_places where id='MU1'`)).rows[0]).toEqual({ name: 'Shop 2', address: 'Main Rd' });
    expect((await q(sqlAfter("case 'mapPlaceDelete'"), ['MU1'])).rowCount).toBe(1);
  });
});

describe('road crossings learned from driving', () => {
  const near = [12, 12.2, 78, 78.3];
  const lnAdd = src.indexOf("case 'lnAdd'");
  const after = (s) => { // the first SQL string after [s] inside lnAdd
    const i = src.indexOf(s, lnAdd), a = src.indexOf('`', i), b = src.indexOf('`', a + 1);
    return src.slice(a + 1, b);
  };
  const same = (a, b, hi, ho) => q(after('const same ='), [(a[0] + b[0]) / 2, (a[1] + b[1]) / 2, Math.abs(((ho - hi + 540) % 360) - 180)]);
  const list = async () => (await q(sqlAfter('async function linksNear'), near)).rows;

  test('others see it only after two different drivers', async () => {
    const a = [12.1100, 78.1510], b = [12.1100, 78.1511];
    await q(after("newId('L')"), ['L1', ...a, ...b, 10, 190, 'a@x']);
    expect(await list()).toHaveLength(0);
    await q(after('if (same)'), ['L1', 'a@x']); // the same driver again does not count
    expect(await list()).toHaveLength(0);
    await q(after('if (same)'), ['L1', 'b@x']);
    const l = await list();
    expect(l).toHaveLength(1);
    expect(l[0]).toMatchObject({ id: 'L1', n: 2, hi: 10, ho: 190 });
    expect(JSON.stringify(l)).not.toContain('@'); // never who drove it
  });
  test('the same crossing is found driven either way, another turn or place is not', async () => {
    const a = [12.11005, 78.1510], b = [12.11005, 78.1511];
    expect((await same(a, b, 12, 188)).rows).toHaveLength(1);
    expect((await same(b, a, 190, 10)).rows).toHaveLength(1);
    expect((await same(a, b, 10, 100)).rows).toHaveLength(0);
    expect((await same([12.112, 78.151], [12.112, 78.1511], 10, 190)).rows).toHaveLength(0);
  });
});
