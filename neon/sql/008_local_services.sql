-- Rentals, guides and gate passes per location (Dec 2026), entered by admins in Admin → Rentals & guides.
--   rental: bike / car rental shops with their vehicles        (e.g. around Goa)
--   guide:  trekking and local guides
--   pass:   places that must be booked before you go (gate pass, forest permit, e-pass); the app tells the traveller
-- Safe to run more than once.
create table if not exists local_services (
  id          text primary key,
  kind        text not null check (kind in ('rental', 'guide', 'pass')),
  name        text not null,                    -- shop / guide / pass name
  area        text not null default '',         -- the town or tourist place it belongs to
  lat         double precision not null,
  lng         double precision not null,
  radius_km   real not null default 0,          -- serves / applies within this distance (pass: 0 = only that place)
  address     text not null default '',
  phone       text not null default '',
  whatsapp    text not null default '',
  opens       text not null default '',         -- HH:MM (00:00–24:00 = open 24 hours)
  closes      text not null default '',
  closed_days text not null default '',         -- weekdays it is closed: 1 = Monday … 7 = Sunday, comma separated
  vehicles    jsonb not null default '[]',      -- rental: [{"t": type, "n": model, "r": rate}]
  covers      text not null default '',         -- guide: treks / places covered, languages
  price       text not null default '',         -- guide's charge or pass fee
  docs        text not null default '',         -- ID / documents to carry
  days_before int not null default 0,           -- pass: book at least this many days ahead
  link        text not null default '',         -- website / booking page
  note        text not null default '',
  active      boolean not null default true,
  by_email    text,
  created     timestamptz not null default now(),
  updated     timestamptz not null default now());
create index if not exists local_services_ll on local_services (lat, lng);
