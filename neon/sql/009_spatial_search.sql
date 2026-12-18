-- Faster "places near here" and name search (both extensions are available on Neon).
--  * PostGIS: a geography point per place with a GiST index, so ST_DWithin finds the places within r metres from
--    the index instead of a latitude range scan (the old (lat, lng) b-tree only narrowed by latitude).
--  * pg_trgm: a trigram index for the admin's place-database search (LIKE '%words%' could not use any index).
create extension if not exists postgis;
create extension if not exists pg_trgm;

alter table place_db add column if not exists geog geography(Point, 4326)
  generated always as (case when lat is null or lng is null then null
    else st_setsrid(st_makepoint(lng, lat), 4326)::geography end) stored;
create index if not exists place_db_geog on place_db using gist (geog);

alter table places add column if not exists geog geography(Point, 4326)
  generated always as (case when lat is null or lng is null then null
    else st_setsrid(st_makepoint(lng, lat), 4326)::geography end) stored;
create index if not exists places_geog on places using gist (geog);

-- the exact expression the dbList search uses
create index if not exists place_db_name_trgm on place_db
  using gin (lower(name || ' ' || coalesce(region, '')) gin_trgm_ops);
