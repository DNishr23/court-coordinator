-- Court Coordinator: core tables
-- Operational data lives in `public` (exposed to the app through row-level security).
-- Skill data, secrets and the raw event log live in `private`, which the API never exposes.

create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;

create schema if not exists private;
revoke all on schema private from public;

------------------------------------------------------------------------------
-- Sport formats: everything sport-specific lives here, so a new sport is a new row
------------------------------------------------------------------------------

create table public.formats (
  code               text primary key check (code ~ '^[a-z0-9-]{3,40}$'),
  sport              text not null,                      -- badminton, pickleball, tennis ...
  name               text not null,                      -- shown to people: "Badminton doubles"
  players_per_side   smallint not null check (players_per_side between 1 and 11),
  sides              smallint not null default 2 check (sides = 2),   -- two sides for every sport so far
  venue_word         text not null default 'court',       -- court, table, field
  sets_to_win        smallint not null default 1 check (sets_to_win between 1 and 5),
  target_score       smallint check (target_score > 0),  -- usual winning score; null = not scored
  min_winning_score  smallint check (min_winning_score > 0),  -- below this a score is a mistake
  max_score          smallint not null default 99,
  min_game_minutes   smallint not null default 3,        -- shorter games are wrong starts
  max_game_minutes   smallint not null default 45,       -- longer games were left running
  active             boolean not null default true
);

insert into public.formats
  (code, sport, name, players_per_side, venue_word, sets_to_win, target_score, min_winning_score, max_score, min_game_minutes, max_game_minutes)
values
  ('badminton-doubles',    'badminton',    'Badminton doubles',    2, 'court', 1, 21, 11, 30, 3, 45),
  ('badminton-singles',    'badminton',    'Badminton singles',    1, 'court', 1, 21, 11, 30, 3, 45),
  ('pickleball-doubles',   'pickleball',   'Pickleball doubles',   2, 'court', 1, 11, 11, 30, 3, 40),
  ('pickleball-singles',   'pickleball',   'Pickleball singles',   1, 'court', 1, 11, 11, 30, 3, 40),
  ('tennis-doubles',       'tennis',       'Tennis doubles',       2, 'court', 1,  6,  4,  7, 10, 120),
  ('tennis-singles',       'tennis',       'Tennis singles',       1, 'court', 1,  6,  4,  7, 10, 120),
  ('table-tennis-singles', 'table tennis', 'Table tennis singles', 1, 'table', 3, 11, 11, 30, 3, 30),
  ('table-tennis-doubles', 'table tennis', 'Table tennis doubles', 2, 'table', 3, 11, 11, 30, 3, 30),
  ('padel',                'padel',        'Padel',                2, 'court', 1,  6,  4,  7, 10, 120),
  ('volleyball-6s',        'volleyball',   'Volleyball 6s',        6, 'court', 2, 25, 15, 40, 10, 90),
  ('futsal-5s',            'futsal',       'Futsal 5-a-side',      5, 'field', 1, null, null, 30, 5, 60);

------------------------------------------------------------------------------
-- Groups and staff
------------------------------------------------------------------------------

create table public.groups (
  id          uuid primary key default gen_random_uuid(),
  name        text not null check (length(name) between 1 and 80),
  slug        text not null unique check (slug ~ '^[a-z0-9-]{3,40}$'),
  timezone    text not null default 'America/Chicago',
  format_code text not null default 'badminton-doubles' references public.formats (code),
  -- Players open the board with this code in the link; no account needed.
  join_code   text not null unique
              default translate(encode(extensions.gen_random_bytes(9), 'base64'), '+/', '-_'),
  owner_id    uuid not null references auth.users (id),
  created_at  timestamptz not null default now()
);

-- Staff only. Players are not members and never log in.
create table public.group_members (
  group_id          uuid not null references public.groups (id) on delete cascade,
  user_id           uuid not null references auth.users (id) on delete cascade,
  role              text not null check (role in ('admin', 'co_organizer')),
  -- Allowed to unlock skill data with the tier code (BR-03). Admin role alone is not enough (BR-02).
  can_unlock_skill  boolean not null default false,
  added_at          timestamptz not null default now(),
  primary key (group_id, user_id),
  check (not can_unlock_skill or role = 'admin')
);

create table public.group_settings (
  group_id          uuid primary key references public.groups (id) on delete cascade,
  courts            smallint not null default 2 check (courts between 1 and 12),
  hold_max_minutes  smallint not null default 999 check (hold_max_minutes >= 0),
  scoring_enabled   boolean  not null default false,
  default_end_time  time,
  updated_at        timestamptz not null default now()
);

------------------------------------------------------------------------------
-- Players
------------------------------------------------------------------------------

create table public.players (
  id           bigint generated always as identity primary key,
  group_id     uuid not null references public.groups (id) on delete cascade,
  name         text not null check (length(trim(name)) between 1 and 40),
  active       boolean not null default true,
  is_guest     boolean not null default false,
  guest_date   date,
  legacy_id    integer,                      -- id in the old artifact, kept for the migration
  created_at   timestamptz not null default now(),
  check (is_guest = (guest_date is not null))
);
create unique index players_unique_name
  on public.players (group_id, lower(trim(name))) where not is_guest;
create unique index players_unique_legacy
  on public.players (group_id, legacy_id) where legacy_id is not null;

-- Week-to-week balance (BR-09 item 4). Carried between sessions; guests never get a row.
create table public.player_balance (
  player_id    bigint primary key references public.players (id) on delete cascade,
  sessions     integer not null default 0 check (sessions >= 0),
  games        integer not null default 0 check (games >= 0),
  credit       numeric(2,1) not null default 0 check (credit between -3 and 3),
  updated_at   timestamptz not null default now()
);

------------------------------------------------------------------------------
-- Sessions and games
------------------------------------------------------------------------------

create table public.sessions (
  id              bigint generated always as identity primary key,
  group_id        uuid not null references public.groups (id) on delete cascade,
  status          text not null default 'live' check (status in ('live', 'ended')),
  -- Copied from the group at the start, so history stays right if the group changes sport.
  format_code     text not null references public.formats (code),
  court_count     smallint not null check (court_count between 1 and 12),
  started_at      timestamptz not null default now(),
  planned_end_at  timestamptz,
  ended_at        timestamptz,
  started_by      uuid references auth.users (id),
  check ((status = 'ended') = (ended_at is not null))
);
-- One live session per group.
create unique index sessions_one_live on public.sessions (group_id) where status = 'live';
create index sessions_group_started on public.sessions (group_id, started_at desc);

-- Who is at a session and their queue state. This is what the match engine reads.
create table public.session_players (
  session_id      bigint not null references public.sessions (id) on delete cascade,
  player_id       bigint not null references public.players (id) on delete cascade,
  status          text not null default 'play'
                  check (status in ('play', 'rest1', 'rest2', 'break', 'out')),
  leaves_at       timestamptz,
  joined_at       timestamptz not null default now(),
  -- Time present (BR-09 item 4): closed periods plus the open one, if any.
  present_ms      bigint not null default 0 check (present_ms >= 0),
  present_since   timestamptz,
  -- Queue position: when they last came off court or rejoined, and total time waited.
  waiting_since   timestamptz,
  waited_ms       bigint not null default 0 check (waited_ms >= 0),
  games_played    smallint not null default 0 check (games_played >= 0),
  -- Head start from last week's balance, fixed when the session starts (-2 to 2).
  carry_bonus     smallint not null default 0 check (carry_bonus between -2 and 2),
  primary key (session_id, player_id)
);
create index session_players_player on public.session_players (player_id);

create table public.games (
  id           bigint generated always as identity primary key,
  session_id   bigint not null references public.sessions (id) on delete cascade,
  seq          integer not null,                          -- order within the session
  court_no     smallint not null check (court_no >= 1),
  status       text not null default 'on_court' check (status in ('on_court', 'finished', 'void')),
  started_at   timestamptz not null default now(),
  ended_at     timestamptz,
  check ((status = 'on_court') = (ended_at is null)),
  unique (session_id, seq)
);
-- One game per court at a time.
create unique index games_one_per_court on public.games (session_id, court_no) where status = 'on_court';
create index games_session on public.games (session_id, started_at);

-- Score per set and side: one row each, so any sport's scoring fits (1 set or 5, any points).
create table public.game_scores (
  game_id   bigint not null references public.games (id) on delete cascade,
  set_no    smallint not null check (set_no between 1 and 9),
  side      smallint not null check (side between 1 and 2),
  points    smallint not null check (points between 0 and 99),
  primary key (game_id, set_no, side)
);

-- Who played in each game, on which side. A swap closes one row (left_at) and adds the replacement.
create table public.game_players (
  game_id     bigint not null references public.games (id) on delete cascade,
  player_id   bigint not null references public.players (id) on delete cascade,
  side        smallint not null check (side between 1 and 2),
  slot        smallint not null check (slot between 1 and 11),   -- up to the format's players per side
  joined_at   timestamptz not null default now(),
  left_at     timestamptz,                               -- set when swapped off
  primary key (game_id, player_id)
);
-- Each place on a side is held by one player at a time.
create unique index game_players_slot on public.game_players (game_id, side, slot) where left_at is null;
create index game_players_player on public.game_players (player_id);

------------------------------------------------------------------------------
-- Private: skill data, secrets, raw events
------------------------------------------------------------------------------

-- Tiers and Flex (BR-01, BR-03). Never readable through the API.
create table private.player_skill (
  player_id    bigint primary key references public.players (id) on delete cascade,
  tier         char(1) not null check (tier in ('A', 'B', 'C')),
  flex         boolean not null default false,
  updated_at   timestamptz not null default now(),
  updated_by   uuid references auth.users (id)
);

-- Match style is skill information (BR-04), so it is kept out of public tables.
create table private.group_style (
  group_id        uuid primary key references public.groups (id) on delete cascade,
  default_mode    text not null default 'bal' check (default_mode in ('bal', 'comp')),
  tier_code_hash  text,                                   -- bcrypt; never the code itself
  updated_at      timestamptz not null default now()
);

create table private.session_style (
  session_id  bigint primary key references public.sessions (id) on delete cascade,
  mode        text not null default 'bal' check (mode in ('bal', 'comp'))
);

-- A tier-code unlock lasts until locked or until it expires (BR-03: default is hidden).
create table private.skill_unlocks (
  group_id     uuid not null references public.groups (id) on delete cascade,
  user_id      uuid not null references auth.users (id) on delete cascade,
  unlocked_at  timestamptz not null default now(),
  expires_at   timestamptz not null,
  primary key (group_id, user_id)
);

-- Append-only raw event log: the source for the analytics pipeline (phase 3).
create table private.event_log (
  id           bigint generated always as identity primary key,
  -- No cascades: the log is append-only, so groups and sessions with history cannot be deleted.
  group_id     uuid not null references public.groups (id),
  session_id   bigint references public.sessions (id),
  event_type   text not null check (event_type in (
                 'player_added', 'player_updated', 'skill_changed',
                 'session_started', 'session_ended',
                 'player_status_changed', 'player_joined',
                 'game_started', 'game_finished', 'game_voided',
                 'balance_updated', 'legacy_import')),
  occurred_at  timestamptz not null default now(),
  actor_id     uuid,
  payload      jsonb not null default '{}'::jsonb
);
create index event_log_group_time on private.event_log (group_id, occurred_at);

create function private.block_event_changes() returns trigger
language plpgsql as $$
begin
  raise exception 'event_log is append-only';
end $$;

create trigger event_log_append_only
  before update or delete on private.event_log
  for each row execute function private.block_event_changes();
