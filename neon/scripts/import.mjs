// One-time import of your Google Sheet / Excel data into Neon.
// Put CSV files in neon/data/ named after the table they go into:
//   place_db.csv  (PlaceDB tab / Tourist_Places_DB.xlsx — already included)
//   requests.csv  places.csv  fees.csv  support.csv  place_cache.csv   (optional: Google Sheets → File → Download → CSV, one per tab)
// Column headers can be the sheet's own (adminNote, addedBy, ...). Rows that already exist are skipped,
// so running it again is safe.
// Usage: DATABASE_URL=postgres://... node scripts/import.mjs   (DATE_ORDER=DMY or MDY for dates like 10/11/2026; default DMY)
import { existsSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parse } from 'csv-parse/sync';
import pg from 'pg';

const dataDir = join(dirname(fileURLToPath(import.meta.url)), '..', 'data');
const url = process.env.DATABASE_URL;
if (!url) throw new Error('DATABASE_URL is not set');
const DMY = (process.env.DATE_ORDER || 'DMY').toUpperCase() !== 'MDY';
const client = new pg.Client({ connectionString: url, ssl: /localhost|127\.0\.0\.1/.test(url) ? false : { rejectUnauthorized: true } });
await client.connect();

const TABLES = ['place_db', 'requests', 'places', 'fees', 'support', 'place_cache'];
const norm = (s) => String(s).toLowerCase().replace(/[^a-z0-9]/g, '');

function toDate(v) {
  const s = String(v).trim();
  if (!s) return null;
  const m = s.match(/^(\d{1,2})[/.-](\d{1,2})[/.-](\d{4})(?:[ T](\d{1,2}):(\d{2})(?::(\d{2}))?)?/);
  if (m) {
    const [d, mo] = DMY ? [+m[1], +m[2]] : [+m[2], +m[1]];
    const dt = new Date(+m[3], mo - 1, d, +(m[4] || 0), +(m[5] || 0), +(m[6] || 0));
    return isNaN(dt.getTime()) ? null : dt.toISOString();
  }
  const dt = new Date(s);
  return isNaN(dt.getTime()) ? null : dt.toISOString();
}

let total = 0;
for (const table of TABLES) {
  const file = join(dataDir, `${table}.csv`);
  if (!existsSync(file)) continue;
  const cols = (await client.query(
    `select column_name, data_type from information_schema.columns where table_schema='public' and table_name=$1 order by ordinal_position`, [table])).rows;
  const byNorm = new Map(cols.map((c) => [norm(c.column_name), c]));
  const rows = parse(readFileSync(file, 'utf8'), { columns: true, skip_empty_lines: true, bom: true, relax_column_count: true });
  if (!rows.length) continue;
  const map = Object.keys(rows[0]).map((h) => [h, byNorm.get(norm(h))]).filter(([, c]) => c);
  const pk = (await client.query(
    `select a.attname from pg_index i join pg_attribute a on a.attrelid=i.indrelid and a.attnum = any(i.indkey) where i.indrelid=$1::regclass and i.indisprimary`, [table])).rows[0]?.attname;
  const conv = (c, v) => {
    if (v == null || v === '') return c.column_name === 'media' ? '[]' : null;
    if (c.data_type === 'boolean') return /^(true|1|yes)$/i.test(String(v).trim());
    if (c.data_type === 'double precision') { const n = parseFloat(String(v).replace(',', '.')); return isFinite(n) ? n : null; }
    if (c.data_type.startsWith('timestamp') || c.data_type === 'date') return toDate(v);
    if (c.data_type === 'jsonb') { try { return JSON.stringify(JSON.parse(v)); } catch { return c.column_name === 'media' ? '[]' : null; } }
    return String(v);
  };
  let added = 0;
  for (let i = 0; i < rows.length; i += 500) {
    const part = rows.slice(i, i + 500).filter((r) => !pk || String(r[map.find(([, c]) => c.column_name === pk)?.[0]] ?? '').trim());
    if (!part.length) continue;
    const names = map.map(([, c]) => `"${c.column_name}"`).join(',');
    const vals = [], ph = [];
    part.forEach((r, k) => {
      ph.push('(' + map.map((_, j) => `$${k * map.length + j + 1}`).join(',') + ')');
      map.forEach(([h, c]) => vals.push(conv(c, r[h])));
    });
    const res = await client.query(`insert into ${table} (${names}) values ${ph.join(',')} on conflict do nothing`, vals);
    added += res.rowCount ?? 0;
  }
  console.log(`${table}: ${added} new rows (of ${rows.length} in the file)`);
  total += added;
}
await client.end();
console.log(`Done — ${total} rows imported.`);
