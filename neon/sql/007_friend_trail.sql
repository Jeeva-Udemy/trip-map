-- Friends' locations without signal: the app keeps the points it could not send and uploads them together when
-- the network comes back, so friends see the road you took while out of coverage (not just a jump).
-- Points are kept 12 hours, only while the person shares their location. Safe to run more than once.

create table if not exists friend_trail (
  email  text not null,
  at     timestamptz not null,               -- when the GPS point was taken (on the phone)
  lat    double precision not null,
  lng    double precision not null,
  acc    real,
  primary key (email, at));

create index if not exists friend_trail_at on friend_trail (at);
