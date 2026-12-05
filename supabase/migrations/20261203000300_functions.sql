-- Court Coordinator: write functions and the player board
--
-- Every change to the app goes through one of these functions. Each checks the caller's
-- role, changes the tables and appends to private.event_log in the same transaction.
-- They run as the table owner (security definer) because callers have read-only grants.

------------------------------------------------------------------------------
-- Internal helpers
------------------------------------------------------------------------------

create function private.log_event(
  p_group uuid, p_session bigint, p_type text, p_payload jsonb default '{}'::jsonb)
returns void
language sql security definer set search_path = '' as $$
  insert into private.event_log (group_id, session_id, event_type, actor_id, payload)
  values (p_group, p_session, p_type, auth.uid(), coalesce(p_payload, '{}'::jsonb))
$$;

create function private.require(p_ok boolean, p_message text)
returns void
language plpgsql as $$
begin
  if not coalesce(p_ok, false) then
    raise exception using errcode = '42501', message = p_message;
  end if;
end $$;

-- Close a player's open "present" period (break, out, end of session).
create function private.close_presence(p_session bigint, p_player bigint, p_at timestamptz)
returns void
language sql security definer set search_path = '' as $$
  update public.session_players
     set present_ms = present_ms + greatest(0, (extract(epoch from (p_at - present_since)) * 1000)::bigint),
         present_since = null
   where session_id = p_session and player_id = p_player and present_since is not null
$$;

------------------------------------------------------------------------------
-- Groups, staff, roster (admin)
------------------------------------------------------------------------------

create function public.create_group(p_name text, p_slug text, p_format text default 'badminton-doubles')
returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_group uuid;
begin
  perform private.require(auth.uid() is not null, 'Sign in first.');
  perform private.require(exists (select 1 from public.formats where code = p_format and active), 'Unknown format.');
  insert into public.groups (name, slug, owner_id, format_code)
  values (trim(p_name), lower(p_slug), auth.uid(), p_format)
  returning id into v_group;
  insert into public.group_settings (group_id) values (v_group);
  insert into private.group_style (group_id) values (v_group);
  insert into public.group_members (group_id, user_id, role, can_unlock_skill)
  values (v_group, auth.uid(), 'admin', true);
  return v_group;
end $$;

-- Owner adds or changes a staff member by the email they signed in with.
create function public.set_member(p_group uuid, p_email text, p_role text, p_can_unlock_skill boolean default false)
returns void
language plpgsql security definer set search_path = '' as $$
declare v_user uuid;
begin
  perform private.require(
    exists (select 1 from public.groups where id = p_group and owner_id = auth.uid()),
    'Only the group owner can change staff.');
  select id into v_user from auth.users where lower(email) = lower(trim(p_email));
  perform private.require(v_user is not null, 'That person needs to sign in once first.');
  if p_role is null then
    delete from public.group_members where group_id = p_group and user_id = v_user and user_id <> auth.uid();
    return;
  end if;
  insert into public.group_members (group_id, user_id, role, can_unlock_skill)
  values (p_group, v_user, p_role, p_can_unlock_skill and p_role = 'admin')
  on conflict (group_id, user_id) do update
    set role = excluded.role, can_unlock_skill = excluded.can_unlock_skill;
end $$;

create function public.update_settings(
  p_group uuid, p_courts smallint, p_hold_max_minutes smallint,
  p_scoring_enabled boolean, p_default_end_time time)
returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require(private.is_admin(p_group), 'Admins only.');
  update public.group_settings
     set courts = coalesce(p_courts, courts),
         hold_max_minutes = coalesce(p_hold_max_minutes, hold_max_minutes),
         scoring_enabled = coalesce(p_scoring_enabled, scoring_enabled),
         default_end_time = p_default_end_time,
         updated_at = now()
   where group_id = p_group;
end $$;

-- Change the group's sport or format. Takes effect from the next session; history keeps its own.
create function public.set_group_format(p_group uuid, p_format text)
returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require(private.is_admin(p_group), 'Admins only.');
  perform private.require(exists (select 1 from public.formats where code = p_format and active), 'Unknown format.');
  update public.groups set format_code = p_format where id = p_group;
end $$;

create function public.add_player(p_group uuid, p_name text)
returns bigint
language plpgsql security definer set search_path = '' as $$
declare v_player bigint;
begin
  perform private.require(private.is_admin(p_group), 'Admins only.');
  insert into public.players (group_id, name) values (p_group, trim(p_name)) returning id into v_player;
  insert into public.player_balance (player_id) values (v_player);
  perform private.log_event(p_group, null, 'player_added',
    jsonb_build_object('player_id', v_player, 'name', trim(p_name)));
  return v_player;
end $$;

create function public.update_player(p_player bigint, p_name text, p_active boolean)
returns void
language plpgsql security definer set search_path = '' as $$
declare v_group uuid := private.group_of_player(p_player);
begin
  perform private.require(private.is_admin(v_group), 'Admins only.');
  update public.players
     set name = coalesce(trim(p_name), name), active = coalesce(p_active, active)
   where id = p_player and not is_guest;
  perform private.log_event(v_group, null, 'player_updated',
    jsonb_build_object('player_id', p_player, 'name', p_name, 'active', p_active));
end $$;

------------------------------------------------------------------------------
-- Skill data: only behind the tier code (BR-01 to BR-04)
------------------------------------------------------------------------------

create function public.set_tier_code(p_group uuid, p_new_code text, p_current_code text default null)
returns void
language plpgsql security definer set search_path = '' as $$
declare v_hash text;
begin
  perform private.require(
    exists (select 1 from public.group_members
            where group_id = p_group and user_id = auth.uid() and role = 'admin' and can_unlock_skill),
    'Not allowed.');
  perform private.require(length(coalesce(p_new_code, '')) >= 6, 'Use at least 6 characters.');
  select tier_code_hash into v_hash from private.group_style where group_id = p_group;
  -- Changing an existing code needs the current one.
  perform private.require(
    v_hash is null or v_hash = extensions.crypt(coalesce(p_current_code, ''), v_hash),
    'Current code is wrong.');
  update private.group_style
     set tier_code_hash = extensions.crypt(p_new_code, extensions.gen_salt('bf')), updated_at = now()
   where group_id = p_group;
end $$;

-- Unlock for a limited time. Returns false (not an error) on a wrong code, so the
-- screen can say nothing more specific.
create function public.unlock_skill(p_group uuid, p_code text, p_minutes integer default 120)
returns boolean
language plpgsql security definer set search_path = '' as $$
declare v_hash text;
begin
  if not exists (select 1 from public.group_members
                 where group_id = p_group and user_id = auth.uid() and role = 'admin' and can_unlock_skill) then
    return false;
  end if;
  select tier_code_hash into v_hash from private.group_style where group_id = p_group;
  if v_hash is null or v_hash <> extensions.crypt(coalesce(p_code, ''), v_hash) then
    return false;
  end if;
  insert into private.skill_unlocks (group_id, user_id, expires_at)
  values (p_group, auth.uid(), now() + make_interval(mins => least(greatest(p_minutes, 5), 480)))
  on conflict (group_id, user_id) do update
    set unlocked_at = now(), expires_at = excluded.expires_at;
  return true;
end $$;

create function public.lock_skill(p_group uuid)
returns void
language sql security definer set search_path = '' as $$
  delete from private.skill_unlocks where group_id = p_group and user_id = auth.uid()
$$;

create function public.get_skill(p_group uuid)
returns table (player_id bigint, tier char(1), flex boolean)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require(private.has_skill_access(p_group), 'Not available.');
  return query
    select s.player_id, s.tier, s.flex
    from private.player_skill s join public.players p on p.id = s.player_id
    where p.group_id = p_group;
end $$;

create function public.set_player_skill(p_player bigint, p_tier char(1), p_flex boolean)
returns void
language plpgsql security definer set search_path = '' as $$
declare v_group uuid := private.group_of_player(p_player);
begin
  perform private.require(private.has_skill_access(v_group), 'Not available.');
  insert into private.player_skill (player_id, tier, flex, updated_by)
  values (p_player, upper(p_tier), coalesce(p_flex, false), auth.uid())
  on conflict (player_id) do update
    set tier = excluded.tier, flex = excluded.flex, updated_at = now(), updated_by = auth.uid();
  perform private.log_event(v_group, null, 'skill_changed',
    jsonb_build_object('player_id', p_player, 'tier', upper(p_tier), 'flex', coalesce(p_flex, false)));
end $$;

create function public.get_match_style(p_group uuid)
returns text
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require(private.has_skill_access(p_group), 'Not available.');
  return (select default_mode from private.group_style where group_id = p_group);
end $$;

create function public.set_match_style(p_group uuid, p_mode text)
returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require(private.has_skill_access(p_group), 'Not available.');
  update private.group_style set default_mode = p_mode, updated_at = now() where group_id = p_group;
  update private.session_style ss set mode = p_mode
    from public.sessions s
   where s.id = ss.session_id and s.group_id = p_group and s.status = 'live';
end $$;

------------------------------------------------------------------------------
-- Sessions (co-organizers and admins, BR-07)
------------------------------------------------------------------------------

create function public.start_session(p_group uuid, p_planned_end_at timestamptz default null)
returns bigint
language plpgsql security definer set search_path = '' as $$
declare
  v_session bigint;
  v_active  integer;
  v_courts  smallint;
  v_format  public.formats;
  v_per_game integer;
begin
  perform private.require(private.is_staff(p_group), 'Staff only.');
  select f.* into v_format from public.formats f join public.groups g on g.format_code = f.code where g.id = p_group;
  v_per_game := v_format.players_per_side * v_format.sides;
  select count(*) into v_active from public.players where group_id = p_group and active and not is_guest;
  perform private.require(v_active >= v_per_game, format('Check at least %s players first.', v_per_game));
  select least(courts, greatest(1, v_active / v_per_game))::smallint into v_courts
    from public.group_settings where group_id = p_group;

  insert into public.sessions (group_id, format_code, court_count, planned_end_at, started_by)
  values (p_group, v_format.code, v_courts, p_planned_end_at, auth.uid())
  returning id into v_session;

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
    'players', (select jsonb_agg(player_id order by player_id) from public.session_players where session_id = v_session)));
  return v_session;
end $$;

-- A guest for today (BR-09 item 7): joins the queue now, never on the roster or in the balance.
create function public.add_guest(p_session bigint, p_name text)
returns bigint
language plpgsql security definer set search_path = '' as $$
declare
  v_group  uuid := private.group_of_session(p_session);
  v_player bigint;
begin
  perform private.require(private.is_staff(v_group), 'Staff only.');
  perform private.require(exists (select 1 from public.sessions where id = p_session and status = 'live'), 'Session has ended.');
  insert into public.players (group_id, name, is_guest, guest_date)
  values (v_group, trim(p_name), true, current_date) returning id into v_player;
  insert into public.session_players (session_id, player_id, present_since, waiting_since)
  values (p_session, v_player, now(), now());
  perform private.log_event(v_group, p_session, 'player_joined',
    jsonb_build_object('player_id', v_player, 'guest', true));
  return v_player;
end $$;

-- A roster player arriving after the start.
create function public.join_session(p_session bigint, p_player bigint)
returns void
language plpgsql security definer set search_path = '' as $$
declare v_group uuid := private.group_of_session(p_session);
begin
  perform private.require(private.is_staff(v_group), 'Staff only.');
  perform private.require(private.group_of_player(p_player) = v_group, 'Player is not in this group.');
  perform private.require(exists (select 1 from public.sessions where id = p_session and status = 'live'), 'Session has ended.');
  insert into public.session_players (session_id, player_id, present_since, waiting_since)
  values (p_session, p_player, now(), now())
  on conflict (session_id, player_id) do nothing;
  perform private.log_event(v_group, p_session, 'player_joined',
    jsonb_build_object('player_id', p_player, 'guest', false));
end $$;

-- Players today: Play / Rest 1 / Rest 2 / Break / Out and Leaves at (BR-09 item 5).
create function public.set_player_status(
  p_session bigint, p_player bigint, p_status text, p_leaves_at timestamptz default null)
returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_group uuid := private.group_of_session(p_session);
  v_old   text;
begin
  perform private.require(private.is_staff(v_group), 'Staff only.');
  select status into v_old from public.session_players where session_id = p_session and player_id = p_player for update;
  perform private.require(v_old is not null, 'Player is not in this session.');

  if p_status in ('break', 'out') then
    -- Time away doesn't count as present.
    perform private.close_presence(p_session, p_player, now());
  elsif v_old in ('break', 'out') then
    -- Back from Break or Out: present again, and queued behind everyone already waiting.
    update public.session_players
       set present_since = coalesce(present_since, now()), waiting_since = now()
     where session_id = p_session and player_id = p_player;
  end if;

  update public.session_players
     set status = p_status, leaves_at = p_leaves_at
   where session_id = p_session and player_id = p_player;

  perform private.log_event(v_group, p_session, 'player_status_changed', jsonb_build_object(
    'player_id', p_player, 'from', v_old, 'to', p_status, 'leaves_at', p_leaves_at));
end $$;

------------------------------------------------------------------------------
-- Games
------------------------------------------------------------------------------

-- Put players on a court: one list per side, sized by the session's format.
-- In phase 2 the match engine chooses the players and sides; this function checks the
-- choice is possible and records it.
create function public.start_game(p_session bigint, p_court smallint, p_side1 bigint[], p_side2 bigint[])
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
    exists (select 1 from public.sessions where id = p_session and status = 'live' and p_court between 1 and court_count),
    'No such court in a live session.');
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

-- Finish a game. Scores are optional: one [side 1, side 2] pair per set, e.g. '[[21,17]]'
-- or '[[11,7],[9,11],[11,5]]'. Each set must have a winner who reached the format's minimum.
create function public.finish_game(p_game bigint, p_sets jsonb default null)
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
end $$;

-- Cancel a game that was started by mistake: nobody gets a game, they go back to waiting.
create function public.void_game(p_game bigint)
returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_group   uuid := private.group_of_game(p_game);
  v_session bigint;
begin
  perform private.require(private.is_staff(v_group), 'Staff only.');
  update public.games set status = 'void', ended_at = now()
   where id = p_game and status = 'on_court'
  returning session_id into v_session;
  perform private.require(v_session is not null, 'That game is not on court.');
  update public.session_players sp set waiting_since = now()
    from public.game_players gp
   where gp.game_id = p_game and gp.left_at is null
     and sp.session_id = v_session and sp.player_id = gp.player_id;
  perform private.log_event(v_group, v_session, 'game_voided', jsonb_build_object('game_id', p_game));
end $$;

------------------------------------------------------------------------------
-- End of session and week-to-week balance (BR-09 item 4)
------------------------------------------------------------------------------

create function public.end_session(p_session bigint)
returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_group     uuid := private.group_of_session(p_session);
  v_now       timestamptz := now();
  v_total     numeric;
  v_present   numeric;
  v_count     integer;
begin
  perform private.require(private.is_staff(v_group), 'Staff only.');
  perform private.require(exists (select 1 from public.sessions where id = p_session and status = 'live'), 'Session has ended.');
  perform private.require(not exists (select 1 from public.games where session_id = p_session and status = 'on_court'),
    'Finish or cancel the games on court first.');

  -- Close time present; anyone with a Leaves at time in the past stopped then.
  update public.session_players
     set present_ms = present_ms + greatest(0, (extract(epoch from
           (least(v_now, coalesce(leaves_at, v_now)) - present_since)) * 1000)::bigint),
         present_since = null,
         waited_ms = waited_ms + coalesce(greatest(0, (extract(epoch from (v_now - waiting_since)) * 1000)::bigint), 0),
         waiting_since = null
   where session_id = p_session and present_since is not null;

  -- Fair share = games per minute present across the group x each player's minutes present.
  -- Guests and players who played no games are left out, as in v01.5.
  select sum(sp.games_played), sum(sp.present_ms), count(*)
    into v_total, v_present, v_count
    from public.session_players sp join public.players p on p.id = sp.player_id
   where sp.session_id = p_session and not p.is_guest and sp.games_played > 0;

  if coalesce(v_total, 0) > 0 then
    create temporary table if not exists pg_temp.session_share (player_id bigint, games integer, diff numeric)
      on commit drop;
    delete from pg_temp.session_share;
    insert into pg_temp.session_share
    select sp.player_id, sp.games_played,
           (case when v_present > 0 then v_total * sp.present_ms / v_present else v_total / v_count end)
           - sp.games_played
      from public.session_players sp join public.players p on p.id = sp.player_id
     where sp.session_id = p_session and not p.is_guest and sp.games_played > 0;

    insert into public.player_balance (player_id)
    select player_id from pg_temp.session_share on conflict do nothing;

    update public.player_balance b
       set sessions = b.sessions + 1,
           games = b.games + s.games,
           credit = round(greatest(-3, least(3, b.credit + s.diff)), 1),
           updated_at = v_now
      from pg_temp.session_share s
     where s.player_id = b.player_id;

    perform private.log_event(v_group, p_session, 'balance_updated', (
      select jsonb_agg(jsonb_build_object('player_id', player_id, 'games', games, 'fair_minus_played', round(diff, 2)))
        from pg_temp.session_share));
  end if;

  update public.sessions set status = 'ended', ended_at = v_now where id = p_session;
  -- Guests leave the lists when the session ends, but stay in history.
  update public.players p set active = false
    from public.session_players sp
   where sp.session_id = p_session and sp.player_id = p.id and p.is_guest;

  perform private.log_event(v_group, p_session, 'session_ended', jsonb_build_object(
    'games', (select count(*) from public.games where session_id = p_session and status = 'finished')));
end $$;

------------------------------------------------------------------------------
-- The player board: everything players may see, nothing else (BR-06, BR-08)
------------------------------------------------------------------------------

create function public.get_board(p_join_code text)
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
    'courts', coalesce((
      select jsonb_agg(jsonb_build_object(
               'court', g.court_no, 'started_at', g.started_at,
               'sides', jsonb_build_array(
                 (select jsonb_agg(p.name order by gp.slot) from public.game_players gp
                            join public.players p on p.id = gp.player_id
                           where gp.game_id = g.id and gp.side = 1 and gp.left_at is null),
                 (select jsonb_agg(p.name order by gp.slot) from public.game_players gp
                            join public.players p on p.id = gp.player_id
                           where gp.game_id = g.id and gp.side = 2 and gp.left_at is null)))
             order by g.court_no)
        from public.games g where g.session_id = v_session.id and g.status = 'on_court'), '[]'::jsonb),
    -- Next up: fewest games (after carry-over), then longest wait. Never ordered by skill.
    'next_up', coalesce((
      select jsonb_agg(p.name order by sp.games_played - sp.carry_bonus, sp.waiting_since, p.name)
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

revoke all on all functions in schema public from public, anon;
grant execute on all functions in schema public to authenticated;
-- Players: the board only.
grant execute on function public.get_board(text) to anon;

-- Functions are executable by everyone by default; lock the private ones down again.
revoke all on all functions in schema private from public, anon, authenticated;
grant execute on function
  private.member_role(uuid), private.is_staff(uuid), private.is_admin(uuid),
  private.has_skill_access(uuid), private.group_of_session(bigint),
  private.group_of_game(bigint), private.group_of_player(bigint)
to authenticated;
