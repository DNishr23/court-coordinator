-- Planned rounds: a schedule of rounds worked out ahead, instead of refilling courts one
-- at a time. Each round starts on every open court together; players see what's coming.
--
-- * The plan follows the court times (one game per round while one court is open).
-- * It is worked out by the same match engine, run ahead in a simulation that is rolled
--   back afterwards, so planned rounds follow exactly the live rules (fewest games, mixing,
--   C partners, Flex).
-- * Automatic top-up (on by default): when two planned rounds are left, the rounds that
--   still fit before the courts close are added. When none fit, the plan ends cleanly.
-- * Starting a round re-plans first if someone planned is no longer available (rest, break,
--   out, leaving) or a court in it isn't open.
-- * Team strength per planned game is readable only with the tier code (BR-03, BR-04).

alter table private.event_log drop constraint event_log_event_type_check;
alter table private.event_log add constraint event_log_event_type_check check (event_type in (
  'player_added', 'player_updated', 'skill_changed',
  'session_started', 'session_ended',
  'player_status_changed', 'player_joined',
  'game_started', 'game_finished', 'game_voided',
  'balance_updated', 'legacy_import', 'court_changed',
  'game_undone', 'player_swapped', 'plan_changed', 'round_started'));

alter table public.sessions
  add column plan_mode text not null default 'live' check (plan_mode in ('live', 'rounds')),
  add column round_minutes smallint not null default 8 check (round_minutes between 3 and 60),
  add column plan_auto_extend boolean not null default true;

create table public.planned_games (
  session_id     bigint not null references public.sessions (id) on delete cascade,
  round_no       integer not null check (round_no >= 1),
  court_no       smallint not null,
  planned_start  timestamptz not null,
  side1          bigint[] not null,
  side2          bigint[] not null,
  status         text not null default 'planned' check (status in ('planned', 'started', 'done')),
  game_id        bigint references public.games (id),
  primary key (session_id, round_no, court_no)
);

revoke all on public.planned_games from anon, authenticated;
grant select on public.planned_games to authenticated;
alter table public.planned_games enable row level security;
create policy staff_read on public.planned_games
  for select to authenticated using (private.is_staff(private.group_of_session(session_id)));

------------------------------------------------------------------------------
-- The planner
------------------------------------------------------------------------------

-- Plan rounds from p_from_round, starting at p_start, until no court fits a round or
-- p_max_rounds are planned. Returns how many rounds were planned. Replaces any planned
-- (not yet started) rounds from p_from_round on.
create function private.plan_rounds(p_session bigint, p_from_round integer, p_start timestamptz, p_max_rounds integer default 40)
returns integer
language plpgsql security definer set search_path = '' as $$
declare
  v_len     interval;
  v_t       timestamptz := p_start;
  v_round   integer := p_from_round;
  v_end     timestamptz;
  v_plan    jsonb := '[]'::jsonb;
  v_court   smallint;
  v_pick    record;
  v_game    bigint;
  v_seq     integer;
  v_any     boolean;
  v_next    timestamptz;
  v_players bigint[];
  v_rounds  integer;
begin
  select make_interval(mins => round_minutes) into v_len from public.sessions where id = p_session;
  select max(coalesce(c.closes_at, s.planned_end_at)) into v_end
    from public.session_courts c join public.sessions s on s.id = c.session_id
   where c.session_id = p_session;

  -- Run the engine ahead on the real tables, then roll every change back. Only the
  -- picks, kept in v_plan, survive.
  begin
    -- Games on court now count as finished when the plan starts.
    with ended as (
      update public.games set status = 'finished', ended_at = p_start
       where session_id = p_session and status = 'on_court'
      returning id)
    update public.session_players sp
       set games_played = games_played + 1, waiting_since = p_start
      from public.game_players gp
     where gp.game_id in (select id from ended) and gp.left_at is null
       and sp.session_id = p_session and sp.player_id = gp.player_id;

    loop
      exit when v_round - p_from_round >= p_max_rounds;
      -- Anyone leaving before this round would end is out of the simulation from here.
      update public.session_players set status = 'out'
       where session_id = p_session and leaves_at is not null and leaves_at < v_t + v_len and status <> 'out';

      v_any := false;
      v_players := '{}';
      for v_court in
        select c.court_no from public.session_courts c
         where c.session_id = p_session and not c.closing_after_game
           and c.opens_at <= v_t + interval '1 minute'
           and (c.closes_at is null or c.closes_at >= v_t + v_len)
         order by c.court_no
      loop
        select * into v_pick from private.engine_pick(p_session);
        exit when v_pick.side1 is null;
        select coalesce(max(seq), 0) + 1 into v_seq from public.games where session_id = p_session;
        insert into public.games (session_id, seq, court_no, status, started_at)
        values (p_session, v_seq, v_court, 'on_court', v_t) returning id into v_game;
        insert into public.game_players (game_id, player_id, side, slot, joined_at)
        select v_game, x.id, 1, x.n, v_t from unnest(v_pick.side1) with ordinality x(id, n)
        union all
        select v_game, x.id, 2, x.n, v_t from unnest(v_pick.side2) with ordinality x(id, n);
        update public.session_players set waiting_since = null
         where session_id = p_session and player_id = any (v_pick.side1 || v_pick.side2);
        v_players := v_players || v_pick.side1 || v_pick.side2;
        v_plan := v_plan || jsonb_build_object('round', v_round, 'court', v_court, 'start', v_t,
                                               'side1', to_jsonb(v_pick.side1), 'side2', to_jsonb(v_pick.side2));
        v_any := true;
      end loop;

      if not v_any then
        -- Nothing fits now: jump to the next court opening, if any, else the plan ends.
        select min(c.opens_at) into v_next from public.session_courts c
         where c.session_id = p_session and c.opens_at > v_t + interval '1 minute'
           and (c.closes_at is null or c.closes_at >= c.opens_at + v_len);
        exit when v_next is null or (v_end is not null and v_next + v_len > v_end);
        v_t := v_next;
        continue;
      end if;

      -- The round ends: rest countdown for those sitting out, games counted, waits restart.
      update public.session_players
         set status = case status when 'rest2' then 'rest1' else 'play' end
       where session_id = p_session and status in ('rest1', 'rest2') and not (player_id = any (v_players));
      update public.games set status = 'finished', ended_at = v_t + v_len
       where session_id = p_session and status = 'on_court';
      update public.session_players
         set games_played = games_played + 1, waiting_since = v_t + v_len
       where session_id = p_session and player_id = any (v_players);

      v_t := v_t + v_len;
      v_round := v_round + 1;
    end loop;

    raise exception using errcode = 'P0001', message = 'plan_rollback';
  exception when others then
    if sqlerrm <> 'plan_rollback' then
      raise;
    end if;
  end;

  delete from public.planned_games
   where session_id = p_session and round_no >= p_from_round and status = 'planned';
  insert into public.planned_games (session_id, round_no, court_no, planned_start, side1, side2)
  select p_session, (e ->> 'round')::integer, (e ->> 'court')::smallint, (e ->> 'start')::timestamptz,
         array(select jsonb_array_elements_text(e -> 'side1')::bigint),
         array(select jsonb_array_elements_text(e -> 'side2')::bigint)
    from jsonb_array_elements(v_plan) e;

  select count(distinct (e ->> 'round')) into v_rounds from jsonb_array_elements(v_plan) e;
  return v_rounds;
end $$;

-- Where the next planning run starts: the first round not yet started, and the time it
-- can begin (after the games on court, if any).
create function private.plan_from(p_session bigint, out from_round integer, out start_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select coalesce((select max(round_no) from public.planned_games
                    where session_id = p_session and status in ('started', 'done')), 0) + 1,
         case when exists (select 1 from public.games where session_id = p_session and status = 'on_court')
              then now() + (select make_interval(mins => round_minutes) from public.sessions where id = p_session)
              else now() end
$$;

------------------------------------------------------------------------------
-- Staff functions
------------------------------------------------------------------------------

-- Switch between live refills and planned rounds. Live keeps automatic refill on.
create function public.set_plan_mode(
  p_session bigint, p_mode text, p_round_minutes smallint default null, p_auto_extend boolean default null)
returns integer
language plpgsql security definer set search_path = '' as $$
declare
  v_group  uuid := private.group_of_session(p_session);
  v_from   record;
  v_rounds integer := 0;
begin
  perform private.require(private.is_staff(v_group), 'Staff only.');
  perform private.require(p_mode in ('live', 'rounds'), 'Choose live or rounds.');
  perform private.require(exists (select 1 from public.sessions where id = p_session and status = 'live'), 'Session has ended.');
  perform pg_advisory_xact_lock(p_session);
  update public.sessions
     set plan_mode = p_mode,
         round_minutes = coalesce(p_round_minutes, round_minutes),
         plan_auto_extend = coalesce(p_auto_extend, plan_auto_extend),
         auto_fill = (p_mode = 'live')
   where id = p_session;
  delete from public.planned_games where session_id = p_session and status = 'planned';
  if p_mode = 'rounds' then
    select * into v_from from private.plan_from(p_session);
    v_rounds := private.plan_rounds(p_session, v_from.from_round, v_from.start_at);
  else
    perform public.fill_open_courts(p_session);
  end if;
  perform private.log_event(v_group, p_session, 'plan_changed', jsonb_build_object(
    'mode', p_mode, 'round_minutes', p_round_minutes, 'auto_extend', p_auto_extend, 'rounds', v_rounds));
  return v_rounds;
end $$;

-- Re-plan from the next round (someone arrived or left, a court changed).
create function public.replan(p_session bigint)
returns integer
language plpgsql security definer set search_path = '' as $$
declare
  v_group  uuid := private.group_of_session(p_session);
  v_from   record;
  v_rounds integer;
begin
  perform private.require(private.is_staff(v_group), 'Staff only.');
  perform private.require(exists (select 1 from public.sessions where id = p_session and status = 'live' and plan_mode = 'rounds'),
    'The session is not in planned rounds.');
  perform pg_advisory_xact_lock(p_session);
  select * into v_from from private.plan_from(p_session);
  v_rounds := private.plan_rounds(p_session, v_from.from_round, v_from.start_at);
  perform private.log_event(v_group, p_session, 'plan_changed', jsonb_build_object('replanned_from', v_from.from_round, 'rounds', v_rounds));
  return v_rounds;
end $$;

-- Add rounds after the last planned one ("Plan 1 more round").
create function public.plan_more(p_session bigint, p_rounds integer default 1)
returns integer
language plpgsql security definer set search_path = '' as $$
declare
  v_group  uuid := private.group_of_session(p_session);
  v_last   record;
  v_rounds integer;
  v_len    interval;
begin
  perform private.require(private.is_staff(v_group), 'Staff only.');
  perform private.require(exists (select 1 from public.sessions where id = p_session and status = 'live' and plan_mode = 'rounds'),
    'The session is not in planned rounds.');
  perform pg_advisory_xact_lock(p_session);
  select make_interval(mins => round_minutes) into v_len from public.sessions where id = p_session;
  select max(round_no) as round_no, max(planned_start) as start into v_last
    from public.planned_games where session_id = p_session;
  v_rounds := private.plan_rounds(p_session, coalesce(v_last.round_no, 0) + 1,
                                  greatest(now(), coalesce(v_last.start + v_len, now())), greatest(1, p_rounds));
  perform private.log_event(v_group, p_session, 'plan_changed', jsonb_build_object('added_rounds', v_rounds));
  return v_rounds;
end $$;

-- Start the next planned round on every court in it. Re-plans first if anyone planned is
-- no longer available or a court in the round isn't open; tops the plan up when two
-- rounds or fewer remain (if automatic top-up is on).
create function public.start_round(p_session bigint)
returns integer
language plpgsql security definer set search_path = '' as $$
declare
  v_group  uuid := private.group_of_session(p_session);
  v_sess   public.sessions;
  v_round  integer;
  v_len    interval;
  v_game   record;
  v_id     bigint;
  v_last   record;
begin
  perform private.require(private.is_staff(v_group), 'Staff only.');
  select * into v_sess from public.sessions where id = p_session;
  perform private.require(v_sess.status = 'live' and v_sess.plan_mode = 'rounds', 'The session is not in planned rounds.');
  perform private.require(not exists (select 1 from public.games where session_id = p_session and status = 'on_court'),
    'Finish the games on court first.');
  perform pg_advisory_xact_lock(p_session);
  v_len := make_interval(mins => v_sess.round_minutes);

  -- Rounds whose games have all finished are done.
  update public.planned_games pg set status = 'done'
    from public.games g
   where pg.session_id = p_session and pg.status = 'started' and g.id = pg.game_id and g.status <> 'on_court';

  select min(round_no) into v_round from public.planned_games where session_id = p_session and status = 'planned';
  if v_round is null and v_sess.plan_auto_extend then
    perform private.plan_rounds(p_session, (select private.plan_from(p_session)).from_round, now());
    select min(round_no) into v_round from public.planned_games where session_id = p_session and status = 'planned';
  end if;
  perform private.require(v_round is not null, 'No more rounds fit before the courts close.');

  -- Check the round still works now; if not, plan again from it.
  if exists (
    select 1 from public.planned_games pg
     where pg.session_id = p_session and pg.round_no = v_round
       and (not exists (select 1 from public.session_courts c
                         where c.session_id = p_session and c.court_no = pg.court_no
                           and c.opens_at <= now() and not c.closing_after_game
                           -- enough time left for most of a round (a round running a little
                           -- late shouldn't drop the last one)
                           and (c.closes_at is null or c.closes_at >= now() + v_len * 0.75))
            or exists (select 1 from unnest(pg.side1 || pg.side2) x(id)
                        where not exists (select 1 from public.session_players sp
                                           where sp.session_id = p_session and sp.player_id = x.id
                                             and sp.status = 'play'
                                             and (sp.leaves_at is null or sp.leaves_at > now() + v_len)))))
  then
    perform private.plan_rounds(p_session, v_round, now());
    select min(round_no) into v_round from public.planned_games where session_id = p_session and status = 'planned';
    perform private.require(v_round is not null, 'No more rounds fit before the courts close.');
  end if;

  for v_game in
    select * from public.planned_games where session_id = p_session and round_no = v_round order by court_no
  loop
    v_id := public.start_game(p_session, v_game.court_no, v_game.side1, v_game.side2);
    update public.planned_games set status = 'started', game_id = v_id
     where session_id = p_session and round_no = v_round and court_no = v_game.court_no;
  end loop;

  -- Automatic top-up: keep at least two rounds ahead while courts are open.
  if v_sess.plan_auto_extend
     and (select count(distinct round_no) from public.planned_games
           where session_id = p_session and status = 'planned') < 2 then
    select max(round_no) as round_no, max(planned_start) as start into v_last
      from public.planned_games where session_id = p_session;
    perform private.plan_rounds(p_session, v_last.round_no + 1, greatest(now() + v_len, v_last.start + v_len));
  end if;

  perform private.log_event(v_group, p_session, 'round_started', jsonb_build_object('round', v_round));
  return v_round;
end $$;

-- Team strength per planned game (A=3, B=2, C=1; no tier counts as B). Tier code only.
create function public.get_plan_strength(p_session bigint)
returns table (round_no integer, court_no smallint, side1 integer, side2 integer)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require(private.has_skill_access(private.group_of_session(p_session)), 'Not available.');
  return query
    select pg.round_no, pg.court_no,
           (select sum(case coalesce(s.tier, 'B') when 'A' then 3 when 'C' then 1 else 2 end)::integer
              from unnest(pg.side1) x(id) left join private.player_skill s on s.player_id = x.id),
           (select sum(case coalesce(s.tier, 'B') when 'A' then 3 when 'C' then 1 else 2 end)::integer
              from unnest(pg.side2) x(id) left join private.player_skill s on s.player_id = x.id)
      from public.planned_games pg
     where pg.session_id = p_session;
end $$;

------------------------------------------------------------------------------
-- Fix from step 9: moving a court's closing time compared it with "now" instead of the
-- court's own opening time, so a court opening later failed with a database error.
------------------------------------------------------------------------------

create or replace function public.set_court(
  p_session bigint, p_court smallint, p_opens_at timestamptz, p_closes_at timestamptz, p_label text)
returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_group uuid := private.group_of_session(p_session);
begin
  perform private.require(private.is_staff(v_group), 'Staff only.');
  perform private.require(exists (select 1 from public.sessions where id = p_session and status = 'live'), 'Session has ended.');
  perform private.require(p_closes_at is null or p_closes_at >= coalesce(p_opens_at,
      (select opens_at from public.session_courts where session_id = p_session and court_no = p_court)),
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

------------------------------------------------------------------------------
-- The board shows the plan (names only)
------------------------------------------------------------------------------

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
       where sp.session_id = v_session.id), '[]'::jsonb),
    -- Planned rounds: the round on court and the next two, names only. No strength (BR-01).
    'plan', case when v_session.status = 'live' and v_session.plan_mode = 'rounds' then jsonb_build_object(
      'current_round', (select max(round_no) from public.planned_games
                         where session_id = v_session.id and status in ('started', 'done')),
      'total_rounds', (select max(round_no) from public.planned_games where session_id = v_session.id),
      'next', coalesce((
        select jsonb_agg(jsonb_build_object(
                 'round', r.round_no, 'start', r.start,
                 'games', (select jsonb_agg(jsonb_build_object(
                             'court', pg.court_no,
                             'label', (select c.label from public.session_courts c
                                        where c.session_id = pg.session_id and c.court_no = pg.court_no),
                             'sides', jsonb_build_array(
                               (select jsonb_agg(p.name order by x.n) from unnest(pg.side1) with ordinality x(id, n)
                                  join public.players p on p.id = x.id),
                               (select jsonb_agg(p.name order by x.n) from unnest(pg.side2) with ordinality x(id, n)
                                  join public.players p on p.id = x.id)))
                             order by pg.court_no)
                             from public.planned_games pg
                            where pg.session_id = v_session.id and pg.round_no = r.round_no),
                 'sitting', (select jsonb_agg(p.name order by p.name)
                               from public.session_players sp join public.players p on p.id = sp.player_id
                              where sp.session_id = v_session.id and sp.status <> 'out'
                                and not exists (select 1 from public.planned_games pg
                                                 where pg.session_id = v_session.id and pg.round_no = r.round_no
                                                   and sp.player_id = any (pg.side1 || pg.side2))))
               order by r.round_no)
          from (select round_no, min(planned_start) as start from public.planned_games
                 where session_id = v_session.id and status = 'planned'
                 group by round_no order by round_no limit 2) r), '[]'::jsonb))
    end
  );
end $$;

revoke all on function
  private.plan_rounds(bigint, integer, timestamptz, integer), private.plan_from(bigint)
  from public, anon, authenticated;
revoke all on function
  public.set_plan_mode(bigint, text, smallint, boolean), public.replan(bigint),
  public.plan_more(bigint, integer), public.start_round(bigint), public.get_plan_strength(bigint)
  from public, anon;
grant execute on function
  public.set_plan_mode(bigint, text, smallint, boolean), public.replan(bigint),
  public.plan_more(bigint, integer), public.start_round(bigint), public.get_plan_strength(bigint)
  to authenticated;
