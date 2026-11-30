// Applies every file in ../sql (in name order) to the database in DATABASE_URL.
// Usage: DATABASE_URL=postgres://... node scripts/migrate.mjs
import { readdirSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import pg from 'pg';

const dir = join(dirname(fileURLToPath(import.meta.url)), '..', 'sql');
const url = process.env.DATABASE_URL;
if (!url) throw new Error('DATABASE_URL is not set');
const client = new pg.Client({ connectionString: url, ssl: /localhost|127\.0\.0\.1/.test(url) ? false : { rejectUnauthorized: true } });
await client.connect();
for (const f of readdirSync(dir).filter((x) => x.endsWith('.sql')).sort()) {
  console.log('Applying', f);
  await client.query(readFileSync(join(dir, f), 'utf8'));
}
await client.end();
console.log('Database is up to date.');
