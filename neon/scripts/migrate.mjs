// Applies the files in ../sql (in name order) to the database in DATABASE_URL.
// Each file runs once: applied files are recorded in schema_migrations (with a checksum, so an edited file runs again).
// Usage: DATABASE_URL=postgres://... node scripts/migrate.mjs
import { createHash } from 'node:crypto';
import { readdirSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import pg from 'pg';

const dir = join(dirname(fileURLToPath(import.meta.url)), '..', 'sql');
const url = process.env.DATABASE_URL;
if (!url) throw new Error('DATABASE_URL is not set');
const client = new pg.Client({ connectionString: url, ssl: /localhost|127\.0\.0\.1/.test(url) ? false : { rejectUnauthorized: true } });
await client.connect();
await client.query(`create table if not exists schema_migrations (
  file text primary key, sum text not null, applied timestamptz not null default now())`);
const done = new Map((await client.query('select file, sum from schema_migrations')).rows.map((r) => [r.file, r.sum]));
for (const f of readdirSync(dir).filter((x) => x.endsWith('.sql')).sort()) {
  const sql = readFileSync(join(dir, f), 'utf8');
  const sum = createHash('sha256').update(sql).digest('hex');
  if (done.get(f) === sum) continue;
  console.log('Applying', f);
  await client.query('begin');
  try {
    await client.query(sql);
    await client.query(`insert into schema_migrations (file, sum) values ($1, $2)
      on conflict (file) do update set sum = excluded.sum, applied = now()`, [f, sum]);
    await client.query('commit');
  } catch (e) {
    await client.query('rollback');
    throw e;
  }
}
await client.end();
console.log('Database is up to date.');
