-- New features: road hazards, trip templates, group trips (votes, who reached which stop, expenses),
-- live trip sharing (SOS link), ratings & reviews. Safe to run more than once.

-- Speed breakers, potholes, police checks, accidents… reported with one tap while navigating (Waze-style).
create table if not exists hazards (
  id       text primary key,
  type     text not null,                    -- breaker | pothole | police | accident | flood | other
  lat      double precision not null,
  lng      double precision not null,
  heading  real,                             -- direction the reporter was driving (null = unknown)
  email    text not null,
  created  timestamptz not null default now(),
  expires  timestamptz not null,             -- police / accident go away soon, speed breakers stay long
  ups      int not null default 1,           -- "still there"
  downs    int not null default 0,           -- "not there any more" (hidden after 3)
  voters   text[] not null default '{}');
create index if not exists hazards_ll on hazards (lat, lng);
create index if not exists hazards_expires on hazards (expires);

-- Ready-made trips ("Ooty 2 days", "Madurai temples"), curated by admins; one tap loads the plan.
create table if not exists trip_templates (
  id       text primary key,
  title    text not null,
  dest     text not null,
  lat      double precision,
  lng      double precision,
  days     int not null default 1,
  about    text not null default '',
  trip     jsonb not null,                   -- the trip (places, selection, days), without personal data
  by_email text,
  created  timestamptz not null default now(),
  active   boolean not null default true);

-- A friends' group can share one trip: everyone sees the same plan, votes on places and sees who reached which stop.
create table if not exists group_trips (
  code     text primary key references friend_groups(code) on delete cascade,
  trip_id  text not null,
  trip     jsonb not null,
  by_email text not null,
  updated  timestamptz not null default now());

create table if not exists group_votes (
  code     text not null references friend_groups(code) on delete cascade,
  place    text not null,                    -- place key "Name@lat,lng"
  email    text not null,
  vote     smallint not null,                -- 1 = want to go, -1 = skip
  primary key (code, place, email));

create table if not exists group_reached (
  code     text not null references friend_groups(code) on delete cascade,
  place    text not null,
  email    text not null,
  name     text not null default '',
  at       timestamptz not null default now(),
  primary key (code, place, email));

-- Who paid what during the trip (split equally among the group).
create table if not exists group_expenses (
  id       text primary key,
  code     text not null references friend_groups(code) on delete cascade,
  email    text not null,                    -- who paid
  name     text not null default '',
  amount   numeric(12, 2) not null,
  note     text not null default '',
  created  timestamptz not null default now());
create index if not exists group_expenses_code on group_expenses (code, created);

-- SOS / "share live trip": a link anyone can open (no sign-in) showing where you are and your ETA,
-- until it expires (end of the trip) or you stop it.
create table if not exists live_shares (
  token    text primary key,                 -- long random id in the link
  email    text not null,
  name     text not null default '',
  dest     text not null default '',
  dlat     double precision,
  dlng     double precision,
  lat      double precision,
  lng      double precision,
  heading  real,
  speed    real,
  eta_min  real,
  at       timestamptz,
  created  timestamptz not null default now(),
  expires  timestamptz not null,
  active   boolean not null default true);
create index if not exists live_shares_email on live_shares (email);

-- 1–5 stars and a short line per place, checked by an admin before everyone sees them.
create table if not exists reviews (
  id          text primary key,
  pkey        text not null,                 -- lower(name)@lat,lng (3 decimals), like the fees table
  name        text not null,
  lat         double precision not null,
  lng         double precision not null,
  email       text not null,
  uname       text not null default '',
  stars       smallint not null check (stars between 1 and 5),
  text        text not null default '',
  status      text not null default 'pending', -- pending | approved | rejected
  created     timestamptz not null default now(),
  reviewed_by text,
  reviewed_at timestamptz);
create index if not exists reviews_pkey on reviews (pkey, status);
create index if not exists reviews_ll on reviews (lat, lng);
create index if not exists reviews_status on reviews (status);
create unique index if not exists reviews_one_per_user on reviews (pkey, email);
