-- Shops, offices, clinics, homes and other buildings, added like in Google Maps ("Add a missing place"):
-- users suggest them (an admin checks them first, like tourist places) or an admin adds them directly.
-- They are shown on the map and found in search, but never added to trip plans (those use tourist places only).
alter table requests add column if not exists address text;
alter table requests add column if not exists phone text;
alter table requests add column if not exists website text;

create table if not exists map_places (
  id text primary key, name text not null, category text, address text, phone text, website text,
  lat double precision not null, lng double precision not null,
  geog geography(Point, 4326) generated always as (st_setsrid(st_makepoint(lng, lat), 4326)::geography) stored,
  media jsonb default '[]', added_by text, approved_by text, created timestamptz default now(),
  active boolean default true, request_id text);
create index if not exists map_places_geog on map_places using gist (geog);
create index if not exists map_places_name_trgm on map_places using gin (lower(name) gin_trgm_ops);
