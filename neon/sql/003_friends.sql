-- Friends' locations: groups of up to 10 people joined with a group ID (code).
-- A member's location is kept only while they share it from the app. Safe to run more than once.

create table if not exists friend_groups (
  code     text primary key,                 -- the group ID people type to join (6 letters / digits)
  name     text not null default '',
  owner    text not null,                    -- Google account that made the group
  created  timestamptz not null default now());

create table if not exists friend_members (
  code     text not null references friend_groups(code) on delete cascade,
  email    text not null,
  name     text not null default '',
  sharing  boolean not null default false,   -- location visible to the group right now
  lat      double precision,
  lng      double precision,
  acc      real,
  heading  real,
  speed    real,
  at       timestamptz,                      -- when the location was sent
  joined   timestamptz not null default now(),
  primary key (code, email));

create index if not exists friend_members_email on friend_members (email);
