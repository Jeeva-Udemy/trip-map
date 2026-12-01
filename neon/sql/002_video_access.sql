-- Trip video access: 1 free video per signed-in user, paid subscriptions, and free access given by an admin.
-- Safe to run more than once. Runs automatically when the backend deploys (npm run migrate).

create table if not exists video_access (
  email        text primary key,               -- Google account (lower case)
  free_used_at timestamptz,                    -- when the 1 free video was used (null = still available)
  paid_until   timestamptz,                    -- subscription end (null = never paid)
  comp         boolean not null default false, -- true = free for ever, given by an admin
  comp_by      text,                           -- admin who gave it
  comp_at      timestamptz,
  note         text,                           -- admin note, e.g. "travel blogger"
  videos       integer not null default 0,     -- videos made so far
  updated      timestamptz not null default now());

create table if not exists video_payments (
  id         text primary key,                 -- Razorpay payment link id (plink_...)
  email      text not null,
  amount     integer not null,                 -- rupees
  days       integer not null,                 -- subscription length bought
  status     text not null default 'created',  -- created | paid | expired | cancelled
  url        text,
  payment_id text,
  created    timestamptz not null default now(),
  paid_at    timestamptz);

create index if not exists video_access_comp on video_access (comp);
create index if not exists video_payments_email on video_payments (email, status);
