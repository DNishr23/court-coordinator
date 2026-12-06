-- Step 11: wait for the other courts, stats, and exports.
--
-- Wait for the other courts (live mode, off by default, BR-09 item 9):
--   * When a game finishes and another court still has a game on it, the free court waits
--     so both refill together and the engine picks from everyone at once.
--   * It waits at most 5, 10 or 15 minutes after its own game finished; then it fills.
--   * It doesn't wait for a court that won't be refilled (closing after its game, or too
--     close to closing for another game), and a court that has had no game yet (just
--     opened, or added) fills straight away.
--   * "Fill now" on a court never waits.
--   * There's no server timer yet (pg_cron is a later step): any staff phone with Today
--     open asks for the fill when the wait runs out, and so does the next game finished.
--
-- Stats (operational, BR-06): sessions, games, attendance, waits, partners. Anyone with
-- the board link can read them. Win/loss, win % and partnerships are skill information
-- (section 2) and are readable only with the tier code (BR-03), never from the board.
--
-- Exports (BR-10): games and attendance, for the organizer only (admin role, BR-02). Skill
-- columns are added by the app only from the tier-code functions.

------------------------------------------------------------------------------
-- Wait for the other courts
------------------------------------------------------------------------------

alter table public.sessions
  add column wait_minutes smallint not null default 0 check (wait_minutes in (0, 5, 10, 15));

-- When this court may refill, if it is waiting for another court; null = fill now.
create function private.wait_until(p_session bigint, p_court smallint)
returns timestamptz
language sql stable security definer set search_path = '' as $$
  select max(g.ended_at) + make_interval(mins => s.wait_minutes)
    from public.sessions s
    join public.games g on g.session_id = s.id and g.court_no = p_court and g.status = 'finished'
   where s.id = p_session and s.wait_minutes > 0 and s.plan_mode = 'live'
     -- another court has a game on and will be refilled after it
     and exists (
       select 1 from public.games o
         join public.session_courts c on c.session_id = o.session_id and c.court_no = o.court_no
        where o.session_id = p_session and o.status = 'on_court' and o.court_no <> p_court
          and not c.closing_after_game
          and (c.closes_at is null or c.closes_at - now() >= private.avg_game(p_session)))
   group by s.wait_minutes
$$;

-- Fill every court that is open, empty, has time for a game and isn't waiting.
-- Which courts wait is decided once, before any court fills, so filling one court doesn't
-- make the next one start waiting.
create or replace function public.fill_open_courts(p_session bigint)
returns integer
language plpgsql security definer set search_path = '' as $$
declare
  v_group  uuid := private.group_of_session(p_session);
  v_court  smallint;
  v_hold   smallint[];
  v_pick   record;
  v_count  integer := 0;
begin
  perform private.require(private.is_staff(v_group), 'Staff only.');
  perform pg_advisory_xact_lock(p_session);
  select coalesce(array_agg(c.court_no), '{}') into v_hold
    from public.session_courts c
   where c.session_id = p_session and private.wait_until(p_session, c.court_no) > now();
  for v_court in
    select c.court_no from public.session_courts c
     where c.session_id = p_session order by c.court_no
  loop
    continue when v_court = any (v_hold);
    continue when not private.court_fillable(p_session, v_court);
    select * into v_pick from private.engine_pick(p_session);
    exit when v_pick.side1 is null;
    perform public.start_game(p_session, v_court, v_pick.side1, v_pick.side2);
    v_count := v_count + 1;
  end loop;
  return v_count;
end $$;

-- Set the wait: 0 (refill straight away), 5, 10 or 15 minutes.
create function public.set_wait(p_session bigint, p_minutes smallint)
returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_group uuid := private.group_of_session(p_session);
begin
  perform private.require(private.is_staff(v_group), 'Staff only.');
  perform private.require(p_minutes in (0, 5, 10, 15), 'Choose 0, 5, 10 or 15 minutes.');
  perform private.require(exists (select 1 from public.sessions where id = p_session and status = 'live'), 'Session has ended.');
  update public.sessions set wait_minutes = p_minutes where id = p_session;
  perform private.log_event(v_group, p_session, 'plan_changed', jsonb_build_object('wait_minutes', p_minutes));
  if (select auto_fill from public.sessions where id = p_session) then
    perform public.fill_open_courts(p_session);
  end if;
end $$;

-- Courts that are waiting now, and until when (staff screens use this for the countdown).
create function public.court_waits(p_session bigint)
returns table (court_no smallint, wait_until timestamptz)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require(private.is_staff(private.group_of_session(p_session)), 'Staff only.');
  return query
    select c.court_no, private.wait_until(p_session, c.court_no)
      from public.session_courts c
     where c.session_id = p_session
       and private.wait_until(p_session, c.court_no) > now()
       and not exists (select 1 from public.games g
                        where g.session_id = p_session and g.court_no = c.court_no and g.status = 'on_court')
     order by c.court_no;
end $$;

------------------------------------------------------------------------------
-- Stats anyone with the link can see (operational only, BR-06)
------------------------------------------------------------------------------

-- Ended sessions only, so waits and time present are complete. Players listed by name,
-- never ranked (BR-08).
create function public.get_stats(p_join_code text)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_group uuid;
begin
  select id into v_group from public.groups where join_code = p_join_code;
  if v_group is null then
    return null;
  end if;

  return jsonb_build_object(
    'sessions', (select count(*) from public.sessions where group_id = v_group and status = 'ended'),
    'games', (select count(*) from public.games g join public.sessions s on s.id = g.session_id
               where s.group_id = v_group and s.status = 'ended' and g.status = 'finished'),
    'since', (select min(started_at) from public.sessions where group_id = v_group and status = 'ended'),
    'players', coalesce((
      select jsonb_agg(x order by x ->> 'name') from (
        select jsonb_build_object(
                 'name', p.name,
                 'guest', p.is_guest,
                 'sessions', count(*),
                 'games', sum(sp.games_played),
                 'games_per_session', round(sum(sp.games_played)::numeric / count(*), 1),
                 'wait_per_session', round(sum(sp.waited_ms) / 60000.0 / count(*)),
                 'partners', (select count(distinct gp2.player_id)
                                from public.game_players gp1
                                join public.games g on g.id = gp1.game_id and g.status = 'finished'
                                join public.sessions s2 on s2.id = g.session_id and s2.status = 'ended'
                                join public.game_players gp2 on gp2.game_id = gp1.game_id
                                 and gp2.side = gp1.side and gp2.player_id <> gp1.player_id
                               where gp1.player_id = p.id and gp1.left_at is null and gp2.left_at is null),
                 'last', max(s.started_at)) x
          from public.session_players sp
          join public.sessions s on s.id = sp.session_id and s.status = 'ended'
          join public.players p on p.id = sp.player_id
         where s.group_id = v_group
         group by p.id, p.name, p.is_guest) y), '[]'::jsonb),
    'recent_sessions', coalesce((
      select jsonb_agg(r order by r ->> 'started_at' desc) from (
        select jsonb_build_object(
                 'started_at', s.started_at,
                 'ended_at', s.ended_at,
                 'players', (select count(*) from public.session_players sp where sp.session_id = s.id),
                 'games', (select count(*) from public.games g where g.session_id = s.id and g.status = 'finished'),
                 'courts', s.court_count) r
          from public.sessions s
         where s.group_id = v_group and s.status = 'ended'
         order by s.started_at desc limit 12) z), '[]'::jsonb));
end $$;

------------------------------------------------------------------------------
-- Skill stats: tier code only (BR-03)
------------------------------------------------------------------------------

-- Winner of each scored game: the side that won more sets.
create function private.game_winners(p_group uuid)
returns table (game_id bigint, session_id bigint, winner smallint)
language sql stable security definer set search_path = '' as $$
  select g.id, g.session_id,
         case when sum((s1.points > s2.points)::int) > sum((s2.points > s1.points)::int) then 1
              when sum((s2.points > s1.points)::int) > sum((s1.points > s2.points)::int) then 2 end::smallint
    from public.games g
    join public.sessions s on s.id = g.session_id
    join public.game_scores s1 on s1.game_id = g.id and s1.side = 1
    join public.game_scores s2 on s2.game_id = g.id and s2.side = 2 and s2.set_no = s1.set_no
   where s.group_id = p_group and g.status = 'finished'
   group by g.id, g.session_id
$$;

create function public.get_skill_stats(p_group uuid)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require(private.has_skill_access(p_group), 'Not available.');
  return jsonb_build_object(
    -- Win/loss per player, over games with a score.
    'players', coalesce((
      select jsonb_agg(jsonb_build_object(
               'player_id', x.player_id, 'name', x.name, 'scored', x.scored,
               'wins', x.wins, 'losses', x.scored - x.wins,
               'win_pct', case when x.scored > 0 then round(100.0 * x.wins / x.scored) end)
             order by x.name)
        from (select p.id as player_id, p.name, count(*) as scored,
                     count(*) filter (where w.winner = gp.side) as wins
                from private.game_winners(p_group) w
                join public.game_players gp on gp.game_id = w.game_id and gp.left_at is null
                join public.players p on p.id = gp.player_id
               where w.winner is not null
               group by p.id, p.name) x), '[]'::jsonb),
    -- Partnerships with at least 2 scored games together.
    'partnerships', coalesce((
      select jsonb_agg(jsonb_build_object(
               'a', x.a, 'b', x.b, 'games', x.games, 'wins', x.wins,
               'win_pct', round(100.0 * x.wins / x.games))
             order by x.games desc, x.a, x.b)
        from (select pa.name as a, pb.name as b, count(*) as games,
                     count(*) filter (where w.winner = ga.side) as wins
                from private.game_winners(p_group) w
                join public.game_players ga on ga.game_id = w.game_id and ga.left_at is null
                join public.game_players gb on gb.game_id = w.game_id and gb.left_at is null
                 and gb.side = ga.side and gb.player_id > ga.player_id
                join public.players pa on pa.id = ga.player_id
                join public.players pb on pb.id = gb.player_id
               where w.winner is not null
               group by pa.name, pb.name
              having count(*) >= 2
               order by count(*) desc limit 40) x), '[]'::jsonb),
    -- Match style per session, for the games export (BR-04).
    'session_styles', coalesce((
      select jsonb_agg(jsonb_build_object('session_id', s.id, 'mode', st.mode) order by s.id)
        from public.sessions s join private.session_style st on st.session_id = s.id
       where s.group_id = p_group), '[]'::jsonb));
end $$;

------------------------------------------------------------------------------
-- Exports: organizer only (BR-02, BR-10). No skill columns here.
------------------------------------------------------------------------------

create function public.export_games(p_group uuid)
returns table (session_id bigint, session_started timestamptz, game_no integer, court text,
               started_at timestamptz, ended_at timestamptz, minutes numeric,
               side1 text, side2 text, score text)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require(private.is_admin(p_group), 'Organizer only.');
  return query
    select s.id, s.started_at, g.seq,
           coalesce((select c.label from public.session_courts c
                      where c.session_id = s.id and c.court_no = g.court_no), 'Court ' || g.court_no),
           g.started_at, g.ended_at,
           round(extract(epoch from (g.ended_at - g.started_at)) / 60.0, 1),
           (select string_agg(p.name, ' & ' order by gp.slot) from public.game_players gp
              join public.players p on p.id = gp.player_id
             where gp.game_id = g.id and gp.side = 1 and gp.left_at is null),
           (select string_agg(p.name, ' & ' order by gp.slot) from public.game_players gp
              join public.players p on p.id = gp.player_id
             where gp.game_id = g.id and gp.side = 2 and gp.left_at is null),
           (select string_agg(s1.points || '-' || s2.points, ', ' order by s1.set_no)
              from public.game_scores s1
              join public.game_scores s2 on s2.game_id = s1.game_id and s2.set_no = s1.set_no and s2.side = 2
             where s1.game_id = g.id and s1.side = 1)
      from public.games g join public.sessions s on s.id = g.session_id
     where s.group_id = p_group and g.status = 'finished'
     order by s.started_at, g.seq;
end $$;

create function public.export_attendance(p_group uuid)
returns table (session_id bigint, session_started timestamptz, player_id bigint, player text,
               guest boolean, minutes_present numeric, games smallint, waited_minutes numeric)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require(private.is_admin(p_group), 'Organizer only.');
  return query
    select s.id, s.started_at, p.id, p.name, p.is_guest,
           round((sp.present_ms + coalesce(extract(epoch from (now() - sp.present_since)) * 1000, 0)) / 60000.0),
           sp.games_played,
           round((sp.waited_ms + coalesce(extract(epoch from (now() - sp.waiting_since)) * 1000, 0)) / 60000.0)
      from public.session_players sp
      join public.sessions s on s.id = sp.session_id
      join public.players p on p.id = sp.player_id
     where s.group_id = p_group
     order by s.started_at, p.name;
end $$;

revoke all on function private.wait_until(bigint, smallint), private.game_winners(uuid)
  from public, anon, authenticated;
revoke all on function
  public.set_wait(bigint, smallint), public.court_waits(bigint),
  public.get_skill_stats(uuid), public.export_games(uuid), public.export_attendance(uuid)
  from public, anon;
grant execute on function
  public.set_wait(bigint, smallint), public.court_waits(bigint),
  public.get_skill_stats(uuid), public.export_games(uuid), public.export_attendance(uuid)
  to authenticated;
revoke all on function public.get_stats(text) from public;
grant execute on function public.get_stats(text) to anon, authenticated;

------------------------------------------------------------------------------
-- The board shows which courts are waiting for the other court, and until when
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
      'court_count', v_session.court_count,
      'wait_minutes', v_session.wait_minutes) end,
    -- Courts: every court of the live session that is open, opening later, or still has
    -- a game on it, with its own times. Closed courts drop off.
    'courts', coalesce((
      select jsonb_agg(jsonb_build_object(
               'court', c.court_no, 'label', c.label,
               'opens_at', c.opens_at, 'closes_at', c.closes_at, 'closing', c.closing_after_game,
               'waiting_until', case when g.id is null then private.wait_until(v_session.id, c.court_no) end,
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
