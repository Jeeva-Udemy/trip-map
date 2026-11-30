-- Tour Guide database (Neon Postgres). Safe to run more than once.
-- These are the tables you already created, plus indexes and helper columns.

create table if not exists place_db (            -- was the PlaceDB sheet (tourist place database)
  id text primary key, name text not null, region text, state text, category text,
  lat double precision, lng double precision, source text, added_by text,
  added date, active boolean default true);

create table if not exists requests (            -- was the Requests sheet (suggestions, fees, best times)
  id text primary key, created timestamptz default now(), email text, name text,
  category text, description text, lat double precision, lng double precision,
  media jsonb default '[]', status text, admin_note text, reviewed_by text,
  reviewed_at timestamptz, place_id text, kind text, fee text, ownership text,
  season text, tod text, tip text);

create table if not exists places (              -- was the Places sheet (approved community places)
  id text primary key, name text, category text, description text,
  lat double precision, lng double precision, media jsonb default '[]',
  added_by text, approved_by text, approved_at timestamptz, active boolean default true,
  fee text, ownership text, season text, tod text, tip text);

create table if not exists fees (                -- was the Fees sheet (entry fees + best time)
  key text primary key, name text, lat double precision, lng double precision, fee text,
  reported_by text, approved_by text, updated timestamptz, season text, tod text, tip text);

create table if not exists support (             -- was the Support sheet
  id text primary key, created timestamptz default now(), email text, name text, type text,
  message text, device text, page text, media jsonb default '[]', status text default 'open',
  reply text, replied_by text, replied_at timestamptz);

create table if not exists place_cache (key text primary key, updated timestamptz, json jsonb);

-- fast "places near a point" and name search
create index if not exists place_db_lat_lng on place_db (lat, lng);
create index if not exists place_db_active on place_db (active);
create index if not exists places_active on places (active);
create index if not exists requests_email on requests (email);
create index if not exists requests_status on requests (status);
create index if not exists support_email on support (email);
create index if not exists support_status on support (status);
create index if not exists fees_lat_lng on fees (lat, lng);
