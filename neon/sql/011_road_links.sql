-- Road crossings the map does not have (gaps in the median, ways across to a side road), learned from driving.
-- Only the two ends of the crossing are kept, never the trip. Shown to others once two drivers have used it.
create table if not exists road_links (
  id       text primary key,
  alat     double precision not null,         -- where you leave the first road, driving in direction hin
  alng     double precision not null,
  blat     double precision not null,         -- where you join the second one, driving on in direction hout
  blng     double precision not null,
  hin      real not null,
  hout     real not null,
  drivers  text[] not null default '{}',      -- who has driven it (each counts once)
  created  timestamptz not null default now(),
  updated  timestamptz not null default now());
create index if not exists road_links_ll on road_links (alat, alng);
