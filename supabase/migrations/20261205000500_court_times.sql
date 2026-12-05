-- Court times: each court has its own opening and closing time within a session, so a
-- session can run 1 court for 30 minutes, 2 for an hour, then 1 again. Courts can be added,
-- moved, renamed or closed during the session, and courts refill automatically.
--
-- Rules:
--   * a court is filled only while open, and only if a game can finish before it closes
--     (the session's average game length, like the Leaves at rule)
--   * "close after this game": the game finishes and counts, then the court closes
--   * "close now": the game is cancelled, nobody gets credit, the players go back to waiting
--     (same rule as a swapped-off player, BR-09 item 6)
--   * Game finished refills open courts straight away (BR-09 item 9) unless auto_fill is off
--   * every court change is logged as court_changed

alter table private.event_log drop constraint event_log_event_type_check;
alter table private.event_log add constraint event_log_event_type_check check (event_type in (
  'player_added', 'player_updated', 'skill_changed',
  'session_started', 'session_ended',
  'player_status_changed', 'player_joined',
  'game_started', 'game_finished', 'game_voided',
  'balance_updated', 'legacy_import', 'court_changed'));

alter table public.sessions add column auto_fill boolean not null default true;

create table public.session_courts (
  session_id          bigint not null references public.sessions (id) on delete cascade,
  court_no            smallint not null check (court_no between 1 and 12),
  label               text check (length(trim(label)) between 1 and 30),  -- e.g. "Court 5"; null = "Court <no>"
  opens_at            timestamptz not null,
  closes_at           timestamptz,                                      -- null = open until the session ends
  closing_after_game  boolean not null default false,
  primary key (session_id, court_no),
  check (closes_at is null or closes_at >= opens_at)
);

revoke all on public.session_courts from anon, authenticated;
grant select on public.session_courts to authenticated;
alter table public.session_courts enable row level security;
create policy staff_read on public.session_courts
  for select to authenticated using (private.is_staff(private.group_of_session(session_id)));

-- Courts for sessions that started before this change: open for the whole session.
insert into public.session_courts (session_id, court_no, opens_at, closes_at)
select s.id, n, s.started_at, s.ended_at
  from public.sessions s cross join lateral generate_series(1, s.court_count) n;

------------------------------------------------------------------------------
-- Helpers
------------------------------------------------------------------------------

-- Typical game length this session: average of real games (wrong starts shorter than the
-- format's minimum are ignored); 8 minutes until 3 real games have finished.
create function private.avg_game(p_session bigint)
returns interval
language sql stable security definer set search_path = '' as $$
  select case when count(*) >= 3 then avg(g.ended_at - g.started_at) else interval '8 minutes' end
    from public.games g
    join public.sessions s on s.id = g.session_id
    join public.formats f on f.code = s.format_code
   where g.session_id = p_session and g.status = 'finished'
     and g.ended_at - g.started_at >= make_interval(mins => f.min_game_minutes)
$$;

-- Open now, not closing, and enough time left for a game before it closes.
create function private.court_fillable(p_session bigint, p_court smallint)
returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.session_courts c
     where c.session_id = p_session and c.court_no = p_court
       and c.opens_at <= now() and not c.closing_after_game
       and (c.closes_at is null or c.closes_at - now() >= private.avg_game(p_session))
       and not exists (select 1 from public.games g
                        where g.session_id = p_session and g.court_no = p_court and g.status = 'on_court'))
$$;

------------------------------------------------------------------------------
-- Starting a session with court times
------------------------------------------------------------------------------

drop function public.start_session(uuid, timestamptz);

-- p_courts: optional list of courts, e.g.
--   [{"opens_at": "2026-12-06T09:00:00-06:00", "closes_at": "2026-12-06T11:00:00-06:00"},
--    {"opens_at": "2026-12-06T09:30:00-06:00", "closes_at": "2026-12-06T10:30:00-06:00", "label": "Court 5"}]
-- Left out: the group's usual number of courts, all open now until the planned end.
create function public.start_session(
  p_group uuid, p_planned_end_at timestamptz default null, p_courts jsonb default null)
returns bigint
language plpgsql security definer set search_path = '' as $$
declare
  v_session  bigint;
  v_active   integer;
  v_courts   smallint;
  v_format   public.formats;
  v_per_game integer;
begin
  perform private.require(private.is_staff(p_group), 'Staff only.');
  select f.* into v_format from public.formats f join public.groups g on g.format_code = f.code where g.id = p_group;
  v_per_game := v_format.players_per_side * v_format.sides;
  select count(*) into v_active from public.players where group_id = p_group and active and not is_guest;
  perform private.require(v_active >= v_per_game, format('Check at least %s players first.', v_per_game));

  if p_courts is not null and jsonb_typeof(p_courts) = 'array' and jsonb_array_length(p_courts) > 0 then
    perform private.require(jsonb_array_length(p_courts) <= 12, 'At most 12 courts.');
    v_courts := jsonb_array_length(p_courts);
  else
    select least(courts, greatest(1, v_active / v_per_game))::smallint into v_courts
      from public.group_settings where group_id = p_group;
  end if;

  insert into public.sessions (group_id, format_code, court_count, planned_end_at, started_by)
  values (p_group, v_format.code, v_courts, p_planned_end_at, auth.uid())
  returning id into v_session;

  if p_courts is not null and jsonb_typeof(p_courts) = 'array' and jsonb_array_length(p_courts) > 0 then
    insert into public.session_courts (session_id, court_no, label, opens_at, closes_at)
    select v_session, x.n::smallint, nullif(trim(x.c ->> 'label'), ''),
           coalesce((x.c ->> 'opens_at')::timestamptz, now()),
           coalesce((x.c ->> 'closes_at')::timestamptz, p_planned_end_at)
      from jsonb_array_elements(p_courts) with ordinality x(c, n);
  else
    insert into public.session_courts (session_id, court_no, opens_at, closes_at)
    select v_session, n, now(), p_planned_end_at from generate_series(1, v_courts) n;
  end if;

  insert into private.session_style (session_id, mode)
  select v_session, default_mode from private.group_style where group_id = p_group;

  -- Everyone active joins, with last week's head start (BR-09 item 4).
  insert into public.session_players (session_id, player_id, present_since, waiting_since, carry_bonus)
  select v_session, p.id, now(), now(),
         greatest(-2, least(2, trunc(coalesce(b.credit, 0))))::smallint
    from public.players p left join public.player_balance b on b.player_id = p.id
   where p.group_id = p_group and p.active and not p.is_guest;

  perform private.log_event(p_group, v_session, 'session_started', jsonb_build_object(
    'format', v_format.code, 'court_count', v_courts, 'planned_end_at', p_planned_end_at,
    'courts', (select jsonb_agg(jsonb_build_object('court', court_no, 'opens_at', opens_at, 'closes_at', closes_at)
                                order by court_no) from public.session_courts where session_id = v_session),
    'players', (select jsonb_agg(player_id order by player_id) from public.session_players where session_id = v_session)));
  return v_session;
end $$;

------------------------------------------------------------------------------
-- Filling courts
------------------------------------------------------------------------------

-- Fill every court that is open, empty and has time for a game. Returns games started.
-- A lock per session stops two phones filling at the same moment with the same players.
create function public.fill_open_courts(p_session bigint)
returns integer
language plpgsql security definer set search_path = '' as $$
declare
  v_group  uuid := private.group_of_session(p_session);
  v_court  smallint;
  v_pick   record;
  v_count  integer := 0;
begin
  perform private.require(private.is_staff(v_group), 'Staff only.');
  perform pg_advisory_xact_lock(p_session);
  for v_court in
    select c.court_no from public.session_courts c
     where c.session_id = p_session order by c.court_no
  loop
    continue when not private.court_fillable(p_session, v_court);
    select * into v_pick from private.engine_pick(p_session);
    exit when v_pick.side1 is null;
    perform public.start_game(p_session, v_court, v_pick.side1, v_pick.side2);
    v_count := v_count + 1;
  end loop;
  return v_count;
end $$;

-- Fill one court by hand ("Fill now"). Same engine; needs the court open.
create or replace function public.fill_court(p_session bigint, p_court smallint)
returns bigint
language plpgsql security definer set search_path = '' as $$
declare
  v_group uuid := private.group_of_session(p_session);
  v_pick  record;
begin
  perform private.require(private.is_staff(v_group), 'Staff only.');
  perform pg_advisory_xact_lock(p_session);
  select * into v_pick from private.engine_pick(p_session);
  perform private.require(v_pick.side1 is not null, 'Not enough players waiting.');
  return public.start_game(p_session, p_court, v_pick.side1, v_pick.side2);
end $$;

------------------------------------------------------------------------------
-- Changing courts during a session
------------------------------------------------------------------------------

create function public.add_court(
  p_session bigint, p_opens_at timestamptz default null, p_closes_at timestamptz default null,
  p_label text default null)
returns smallint
language plpgsql security definer set search_path = '' as $$
declare
  v_group uuid := private.group_of_session(p_session);
  v_no    smallint;
begin
  perform private.require(private.is_staff(v_group), 'Staff only.');
  perform private.require(exists (select 1 from public.sessions where id = p_session and status = 'live'), 'Session has ended.');
  select coalesce(max(court_no), 0) + 1 into v_no from public.session_courts where session_id = p_session;
  perform private.require(v_no <= 12, 'At most 12 courts.');
  insert into public.session_courts (session_id, court_no, label, opens_at, closes_at)
  values (p_session, v_no, nullif(trim(p_label), ''), coalesce(p_opens_at, now()),
          coalesce(p_closes_at, (select planned_end_at from public.sessions where id = p_session)));
  update public.sessions set court_count = v_no where id = p_session and court_count < v_no;
  perform private.log_event(v_group, p_session, 'court_changed', jsonb_build_object(
    'action', 'added', 'court', v_no, 'opens_at', coalesce(p_opens_at, now()), 'closes_at', p_closes_at, 'label', p_label));
  if (select auto_fill from public.sessions where id = p_session) then
    perform public.fill_open_courts(p_session);
  end if;
  return v_no;
end $$;

-- Move a court's times or rename it. Times may be null for "now" (opens) / "session end" (closes).
create function public.set_court(
  p_session bigint, p_court smallint, p_opens_at timestamptz, p_closes_at timestamptz, p_label text)
returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_group uuid := private.group_of_session(p_session);
begin
  perform private.require(private.is_staff(v_group), 'Staff only.');
  perform private.require(exists (select 1 from public.sessions where id = p_session and status = 'live'), 'Session has ended.');
  perform private.require(p_closes_at is null or p_closes_at >= coalesce(p_opens_at, now()),
    'A court has to open before it closes.');
  update public.session_courts
     set opens_at = coalesce(p_opens_at, opens_at), closes_at = p_closes_at,
         label = nullif(trim(p_label), ''), closing_after_game = false
   where session_id = p_session and court_no = p_court;
  perform private.require(found, 'No such court.');
  perform private.log_event(v_group, p_session, 'court_changed', jsonb_build_object(
    'action', 'changed', 'court', p_court, 'opens_at', p_opens_at, 'closes_at', p_closes_at, 'label', p_label));
  if (select auto_fill from public.sessions where id = p_session) then
    perform public.fill_open_courts(p_session);
  end if;
end $$;

-- Close a court early. p_when: 'after_game' (default) lets a game on it finish and count;
-- 'now' cancels that game: no credit, its players go back to waiting.
create function public.close_court(p_session bigint, p_court smallint, p_when text default 'after_game')
returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_group uuid := private.group_of_session(p_session);
  v_game  bigint;
begin
  perform private.require(private.is_staff(v_group), 'Staff only.');
  perform private.require(p_when in ('after_game', 'now'), 'Choose after_game or now.');
  perform private.require(exists (select 1 from public.session_courts where session_id = p_session and court_no = p_court),
    'No such court.');
  select id into v_game from public.games
   where session_id = p_session and court_no = p_court and status = 'on_court';

  if v_game is not null and p_when = 'after_game' then
    update public.session_courts set closing_after_game = true
     where session_id = p_session and court_no = p_court;
  else
    if v_game is not null then
      perform public.void_game(v_game);
    end if;
    update public.session_courts
       set opens_at = least(opens_at, now()), closes_at = now(), closing_after_game = false
     where session_id = p_session and court_no = p_court;
  end if;
  perform private.log_event(v_group, p_session, 'court_changed', jsonb_build_object(
    'action', 'closed', 'court', p_court, 'when', p_when, 'cancelled_game', case when p_when = 'now' then v_game end));
end $$;

-- Turn automatic refill on or off for the session.
create function public.set_auto_fill(p_session bigint, p_on boolean)
returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require(private.is_staff(private.group_of_session(p_session)), 'Staff only.');
  update public.sessions set auto_fill = p_on where id = p_session;
  if p_on then
    perform public.fill_open_courts(p_session);
  end if;
end $$;

------------------------------------------------------------------------------
-- Updated: start_game checks the court is open; finish_game closes "after game" courts
-- and refills; the board shows each court's times.
------------------------------------------------------------------------------

create or replace function public.start_game(p_session bigint, p_court smallint, p_side1 bigint[], p_side2 bigint[])
returns bigint
language plpgsql security definer set search_path = '' as $$
declare
  v_group   uuid := private.group_of_session(p_session);
  v_format  public.formats;
  v_players bigint[] := coalesce(p_side1, '{}') || coalesce(p_side2, '{}');
  v_game    bigint;
  v_seq     integer;
  v_now     timestamptz := now();
begin
  perform private.require(private.is_staff(v_group), 'Staff only.');
  perform private.require(
    exists (select 1 from public.sessions where id = p_session and status = 'live'),
    'Session has ended.');
  -- The court must exist, be open now, and not be closing after its current game.
  perform private.require(
    exists (select 1 from public.session_courts c
             where c.session_id = p_session and c.court_no = p_court
               and c.opens_at <= now() and (c.closes_at is null or c.closes_at > now())
               and not c.closing_after_game),
    'That court is not open right now.');
  select f.* into v_format from public.formats f join public.sessions s on s.format_code = f.code where s.id = p_session;
  perform private.require(
    cardinality(p_side1) = v_format.players_per_side and cardinality(p_side2) = v_format.players_per_side,
    format('%s needs %s player(s) per side.', v_format.name, v_format.players_per_side));
  perform private.require(
    (select count(distinct x) from unnest(v_players) x) = cardinality(v_players), 'Pick different players.');
  perform private.require(
    (select count(*) from public.session_players
      where session_id = p_session and player_id = any (v_players) and status = 'play') = cardinality(v_players),
    'Everyone must be in today''s session and set to Play.');
  perform private.require(not exists (
      select 1 from public.game_players gp join public.games g on g.id = gp.game_id
       where g.session_id = p_session and g.status = 'on_court' and gp.left_at is null
         and gp.player_id = any (v_players)),
    'Someone is already playing.');

  select coalesce(max(seq), 0) + 1 into v_seq from public.games where session_id = p_session;
  insert into public.games (session_id, seq, court_no, started_at)
  values (p_session, v_seq, p_court, v_now) returning id into v_game;

  insert into public.game_players (game_id, player_id, side, slot, joined_at)
  select v_game, x.player_id, 1, x.slot, v_now from unnest(p_side1) with ordinality x(player_id, slot)
  union all
  select v_game, x.player_id, 2, x.slot, v_now from unnest(p_side2) with ordinality x(player_id, slot);

  -- Waiting stops for those going on.
  update public.session_players
     set waited_ms = waited_ms + greatest(0, (extract(epoch from (v_now - waiting_since)) * 1000)::bigint),
         waiting_since = null
   where session_id = p_session and player_id = any (v_players);

  -- Rest 1 / Rest 2 count down by one for each game that starts without them.
  update public.session_players
     set status = case status when 'rest2' then 'rest1' else 'play' end
   where session_id = p_session and status in ('rest1', 'rest2') and not (player_id = any (v_players));

  perform private.log_event(v_group, p_session, 'game_started', jsonb_build_object(
    'game_id', v_game, 'seq', v_seq, 'court', p_court,
    'side1', to_jsonb(p_side1), 'side2', to_jsonb(p_side2)));
  return v_game;
end $$;

create or replace function public.finish_game(p_game bigint, p_sets jsonb default null)
returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_group   uuid := private.group_of_game(p_game);
  v_session bigint;
  v_format  public.formats;
  v_now     timestamptz := now();
  v_set     jsonb;
  v_no      integer := 0;
  v_a       integer;
  v_b       integer;
begin
  perform private.require(private.is_staff(v_group), 'Staff only.');
  select f.* into v_format
    from public.formats f join public.sessions s on s.format_code = f.code
    join public.games g on g.session_id = s.id where g.id = p_game;

  if p_sets is not null and jsonb_typeof(p_sets) = 'array' and jsonb_array_length(p_sets) > 0 then
    perform private.require(jsonb_array_length(p_sets) <= v_format.sets_to_win * 2 - 1,
      format('%s has at most %s set(s).', v_format.name, v_format.sets_to_win * 2 - 1));
    for v_set in select value from jsonb_array_elements(p_sets) loop
      v_no := v_no + 1;
      v_a := (v_set ->> 0)::integer;
      v_b := (v_set ->> 1)::integer;
      perform private.require(v_a is not null and v_b is not null and v_a <> v_b
        and least(v_a, v_b) >= 0 and greatest(v_a, v_b) <= v_format.max_score
        and greatest(v_a, v_b) >= coalesce(v_format.min_winning_score, 0),
        format('Set %s score %s-%s doesn''t look right for %s.', v_no, v_set ->> 0, v_set ->> 1, v_format.name));
      insert into public.game_scores (game_id, set_no, side, points)
      values (p_game, v_no, 1, v_a), (p_game, v_no, 2, v_b);
    end loop;
  end if;

  update public.games set status = 'finished', ended_at = v_now
   where id = p_game and status = 'on_court'
  returning session_id into v_session;
  perform private.require(v_session is not null, 'That game is not on court.');

  -- The game counts for those on court when it finishes (BR-09 item 6).
  update public.session_players sp
     set games_played = games_played + 1, waiting_since = v_now
    from public.game_players gp
   where gp.game_id = p_game and gp.left_at is null
     and sp.session_id = v_session and sp.player_id = gp.player_id;

  perform private.log_event(v_group, v_session, 'game_finished', jsonb_build_object(
    'game_id', p_game, 'sets', p_sets,
    'players', (select jsonb_agg(jsonb_build_object('player_id', player_id, 'side', side))
                  from public.game_players where game_id = p_game and left_at is null)));

  -- A court marked "close after this game" closes now.
  update public.session_courts c
     set closes_at = v_now, closing_after_game = false
    from public.games g
   where g.id = p_game and c.session_id = g.session_id and c.court_no = g.court_no
     and c.closing_after_game;

  -- Refill straight away (BR-09 item 9), unless the session refills by hand.
  if (select auto_fill from public.sessions where id = v_session) then
    perform public.fill_open_courts(v_session);
  end if;
end $$;

create or replace function public.get_board(p_join_code text)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_group   public.groups;
  v_session public.sessions;
  v_format  public.formats;
begin
  select * into v_group from public.groups where join_code = p_join_code;
  if v_group.id is null then
    return null;
  end if;
  select * into v_session from public.sessions
   where group_id = v_group.id order by (status = 'live') desc, started_at desc limit 1;
  select * into v_format from public.formats
   where code = coalesce(v_session.format_code, v_group.format_code);

  return jsonb_build_object(
    'group', jsonb_build_object('name', v_group.name),
    'format', jsonb_build_object('name', v_format.name, 'sport', v_format.sport,
                                 'venue_word', v_format.venue_word, 'players_per_side', v_format.players_per_side),
    'session', case when v_session.id is null then null else jsonb_build_object(
      'live', v_session.status = 'live',
      'started_at', v_session.started_at,
      'planned_end_at', v_session.planned_end_at,
      'court_count', v_session.court_count) end,
    -- Courts: every court of the live session that is open, opening later, or still has
    -- a game on it, with its own times. Closed courts drop off.
    'courts', coalesce((
      select jsonb_agg(jsonb_build_object(
               'court', c.court_no, 'label', c.label,
               'opens_at', c.opens_at, 'closes_at', c.closes_at, 'closing', c.closing_after_game,
               'started_at', g.started_at,
               'sides', case when g.id is null then null else jsonb_build_array(
                 (select jsonb_agg(p.name order by gp.slot) from public.game_players gp
                            join public.players p on p.id = gp.player_id
                           where gp.game_id = g.id and gp.side = 1 and gp.left_at is null),
                 (select jsonb_agg(p.name order by gp.slot) from public.game_players gp
                            join public.players p on p.id = gp.player_id
                           where gp.game_id = g.id and gp.side = 2 and gp.left_at is null)) end)
             order by c.court_no)
        from public.session_courts c
        left join public.games g on g.session_id = c.session_id and g.court_no = c.court_no and g.status = 'on_court'
       where c.session_id = v_session.id and v_session.status = 'live'
         and (c.closes_at is null or c.closes_at > now() or g.id is not null)), '[]'::jsonb),
    -- Next up: fewest games (after carry-over), then longest wait. Never ordered by skill.
    'next_up', coalesce((
      select jsonb_agg(p.name order by sp.games_played + sp.games_offset - sp.carry_bonus, sp.waiting_since, p.name)
        from public.session_players sp join public.players p on p.id = sp.player_id
       where sp.session_id = v_session.id and v_session.status = 'live'
         and sp.status = 'play' and sp.waiting_since is not null), '[]'::jsonb),
    'resting', coalesce((
      select jsonb_agg(jsonb_build_object('name', p.name, 'status', sp.status) order by p.name)
        from public.session_players sp join public.players p on p.id = sp.player_id
       where sp.session_id = v_session.id and v_session.status = 'live'
         and sp.status in ('rest1', 'rest2', 'break')), '[]'::jsonb),
    'leaving', coalesce((
      select jsonb_agg(jsonb_build_object('name', p.name, 'leaves_at', sp.leaves_at) order by sp.leaves_at)
        from public.session_players sp join public.players p on p.id = sp.player_id
       where sp.session_id = v_session.id and v_session.status = 'live'
         and sp.leaves_at is not null and sp.status <> 'out'), '[]'::jsonb),
    'recent_results', coalesce((
      select jsonb_agg(r order by r->>'ended_at' desc) from (
        select jsonb_build_object(
                 'ended_at', g.ended_at,
                 'sets', (select jsonb_agg(jsonb_build_array(s1.points, s2.points) order by s1.set_no)
                            from public.game_scores s1
                            join public.game_scores s2 on s2.game_id = s1.game_id and s2.set_no = s1.set_no and s2.side = 2
                           where s1.game_id = g.id and s1.side = 1),
                 'sides', jsonb_build_array(
                   (select jsonb_agg(p.name order by gp.slot) from public.game_players gp
                            join public.players p on p.id = gp.player_id
                           where gp.game_id = g.id and gp.side = 1 and gp.left_at is null),
                   (select jsonb_agg(p.name order by gp.slot) from public.game_players gp
                            join public.players p on p.id = gp.player_id
                           where gp.game_id = g.id and gp.side = 2 and gp.left_at is null))) r
          from public.games g join public.sessions s on s.id = g.session_id
         where s.group_id = v_group.id and g.status = 'finished'
           and exists (select 1 from public.game_scores gs where gs.game_id = g.id)
         order by g.ended_at desc limit 10) x), '[]'::jsonb),
    -- Fairness table: games, wait, different partners, carry-over. All operational (BR-06).
    'fairness', coalesce((
      select jsonb_agg(jsonb_build_object(
               'name', p.name,
               'games', sp.games_played,
               'waited_min', round((sp.waited_ms + coalesce(
                   (extract(epoch from (now() - sp.waiting_since)) * 1000)::bigint, 0)) / 60000.0),
               'partners', (select count(distinct gp2.player_id)
                              from public.game_players gp1
                              join public.games g on g.id = gp1.game_id and g.status = 'finished'
                              join public.game_players gp2 on gp2.game_id = gp1.game_id
                               and gp2.side = gp1.side and gp2.player_id <> gp1.player_id
                             where g.session_id = v_session.id and gp1.player_id = sp.player_id),
               'carry', coalesce(b.credit, 0))
             order by p.name)
        from public.session_players sp
        join public.players p on p.id = sp.player_id
        left join public.player_balance b on b.player_id = p.id
       where sp.session_id = v_session.id), '[]'::jsonb)
  );
end $$;

------------------------------------------------------------------------------
-- Who may call what
------------------------------------------------------------------------------

revoke all on function private.avg_game(bigint), private.court_fillable(bigint, smallint)
  from public, anon, authenticated;
revoke all on function
  public.start_session(uuid, timestamptz, jsonb), public.fill_open_courts(bigint),
  public.add_court(bigint, timestamptz, timestamptz, text),
  public.set_court(bigint, smallint, timestamptz, timestamptz, text),
  public.close_court(bigint, smallint, text), public.set_auto_fill(bigint, boolean)
  from public, anon;
grant execute on function
  public.start_session(uuid, timestamptz, jsonb), public.fill_open_courts(bigint),
  public.add_court(bigint, timestamptz, timestamptz, text),
  public.set_court(bigint, smallint, timestamptz, timestamptz, text),
  public.close_court(bigint, smallint, text), public.set_auto_fill(bigint, boolean)
  to authenticated;
