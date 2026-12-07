-- "Learn from users' picks": when someone types a search and taps a result, the pair is remembered,
-- so the next person typing the same words (or a misspelling close to them) gets that place first.
-- Safe to run more than once.

create table if not exists search_picks (
  q        text not null,                   -- the typed words, normalised (lower case, single spaces)
  name     text not null,
  label    text not null default '',
  lat      double precision not null,
  lng      double precision not null,
  n        int not null default 1,          -- how many different people picked it
  users    text[] not null default '{}',    -- who picked it (a person counts once)
  updated  timestamptz not null default now(),
  primary key (q, name, lat, lng));

create index if not exists search_picks_q on search_picks (q);
create index if not exists search_picks_ll on search_picks (lat, lng);
