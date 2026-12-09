-- Security fixes (Dec 2026): video tickets, place candidates, TomTom proxy counters, crash reports.
-- Safe to run more than once.

-- Every trip video is counted on the server BEFORE it is made. The app gets a signed ticket for that one video;
-- Save / Share only work while the app holds a ticket.
create table if not exists video_tickets (
  nonce   text primary key,
  email   text not null,
  kind    text not null,                      -- comp | paid | free (why this video was allowed)
  created timestamptz not null default now());
create index if not exists video_tickets_email on video_tickets (email, created);

-- Places sent by the app ("addPlaces") wait here. They join the place database when an admin approves them,
-- or when 3 different people sent the same place (same name, ~100 m).
create table if not exists place_candidates (
  key      text not null,                     -- lower(name)@lat,lng (3 decimals)
  email    text not null,
  name     text not null,
  category text,
  lat      double precision not null,
  lng      double precision not null,
  source   text,
  created  timestamptz not null default now(),
  primary key (key, email));
create index if not exists place_candidates_created on place_candidates (created);

-- TomTom proxy use per app pass and minute (replaces the in-memory counter, which every function instance had on its own)
create table if not exists tt_usage (
  who    text not null,                       -- u:<email> or a:<random id>
  minute bigint not null,                     -- unix minute
  n      integer not null default 0,
  primary key (who, minute));
create index if not exists tt_usage_minute on tt_usage (minute);

-- app passes given to signed-out users, per network address and hour (so one address can't make thousands)
create table if not exists pass_issued (
  ip   text not null,
  hour bigint not null,
  n    integer not null default 0,
  primary key (ip, hour));

-- crashes and errors the app sent (with its recent log lines)
create table if not exists crash_reports (
  id      text primary key,
  created timestamptz not null default now(),
  email   text,
  app_ver text,
  device  text,
  error   text,
  stack   text,
  log     text);
create index if not exists crash_reports_created on crash_reports (created);

-- support messages carry the app's recent log lines (only when the user chose to send device details)
alter table support add column if not exists log text;
