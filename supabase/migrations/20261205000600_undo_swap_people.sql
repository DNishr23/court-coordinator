-- Undo, swap, people who run the group, and archiving a group.
--
-- undo_finish   reverses the latest Game finished (within 15 minutes): the game is back on
--               court, nobody keeps the game, and a game the app started on that court
--               afterwards is cancelled so its players go back to waiting.
-- swap_player   someone leaves a game partway through: the next person in Next up takes
--               their place, the timer keeps running, and the game counts for whoever is on
--               court when it finishes. The player coming off gets no credit and either
--               leaves for today (default) or sits out the next game (BR-09 item 6).
-- list_members  the people who run the group, with their sign-in email.
-- set_group_archived  hides a group (e.g. a practice group) from the group list.

alter table private.event_log drop constraint event_log_event_type_check;
alter table private.event_log add constraint event_log_event_type_check check (event_type in (
  'player_added', 'player_updated', 'skill_changed',
  'session_started', 'session_ended',
  'player_status_changed', 'player_joined',
  'game_started', 'game_finished', 'game_voided',
  'balance_updated', 'legacy_import', 'court_changed',
  'game_undone', 'player_swapped'));

alter table public.groups add column archived_at timestamptz;

------------------------------------------------------------------------------
-- Undo the latest Game finished
------------------------------------------------------------------------------

create function public.undo_finish(p_game bigint)
returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_group   uuid := private.group_of_game(p_game);
  v_game    public.games;
  v_next    bigint;
begin
  perform private.require(private.is_staff(v_group), 'Staff only.');
  select * into v_game from public.games where id = p_game for update;
  perform private.require(v_game.status = 'finished', 'That game is not finished.');
  perform private.require(exists (select 1 from public.sessions where id = v_game.session_id and status = 'live'),
    'Session has ended.');
  perform private.require(v_game.ended_at > now() - interval '15 minutes', 'Too late to undo: over 15 minutes ago.');
  perform private.require(not exists (
      select 1 from public.games g where g.session_id = v_game.session_id and g.status = 'finished'
         and g.ended_at > v_game.ended_at),
    'Only the latest finished game can be undone.');
  perform private.require(exists (
      select 1 from public.session_courts c where c.session_id = v_game.session_id and c.court_no = v_game.court_no
         and (c.closes_at is null or c.closes_at > now())),
    'That court has closed since, so the game cannot be put back on it.');

  -- A game started on that court after this one finished (usually the automatic refill)
  -- is cancelled: its players go back to waiting with no credit.
  select id into v_next from public.games
   where session_id = v_game.session_id and court_no = v_game.court_no and status = 'on_court'
     and started_at >= v_game.ended_at;
  if v_next is not null then
    perform public.void_game(v_next);
  end if;
  perform private.require(not exists (
      select 1 from public.games where session_id = v_game.session_id and court_no = v_game.court_no
         and status = 'on_court'),
    'Another game is on that court.');
  -- Its players must not be on another court now.
  perform private.require(not exists (
      select 1 from public.game_players gp join public.games g on g.id = gp.game_id
       where g.session_id = v_game.session_id and g.status = 'on_court' and gp.left_at is null
         and gp.player_id in (select player_id from public.game_players where game_id = p_game and left_at is null)),
    'Someone from that game is already playing again.');

  update public.games set status = 'on_court', ended_at = null where id = p_game;
  delete from public.game_scores where game_id = p_game;
  update public.session_players sp
     set games_played = greatest(0, games_played - 1), waiting_since = null
    from public.game_players gp
   where gp.game_id = p_game and gp.left_at is null
     and sp.session_id = v_game.session_id and sp.player_id = gp.player_id;

  perform private.log_event(v_group, v_game.session_id, 'game_undone',
    jsonb_build_object('game_id', p_game, 'cancelled_refill', v_next));
end $$;

------------------------------------------------------------------------------
-- Swap a player mid-game
------------------------------------------------------------------------------

create function public.swap_player(
  p_game bigint, p_out bigint, p_in bigint default null, p_then text default 'out')
returns bigint
language plpgsql security definer set search_path = '' as $$
declare
  v_group   uuid := private.group_of_game(p_game);
  v_session bigint;
  v_slot    public.game_players;
  v_in      bigint := p_in;
  v_now     timestamptz := now();
begin
  perform private.require(private.is_staff(v_group), 'Staff only.');
  perform private.require(p_then in ('out', 'rest1'), 'Choose out or rest1.');
  select session_id into v_session from public.games where id = p_game and status = 'on_court';
  perform private.require(v_session is not null, 'That game is not on court.');
  select * into v_slot from public.game_players where game_id = p_game and player_id = p_out and left_at is null;
  perform private.require(v_slot.player_id is not null, 'That player is not in this game.');
  perform pg_advisory_xact_lock(v_session);

  -- Default replacement: first in Next up (fewest games after carry-over and leveling,
  -- then longest wait), not leaving soon.
  if v_in is null then
    select sp.player_id into v_in
      from public.session_players sp
     where sp.session_id = v_session and sp.status = 'play' and sp.waiting_since is not null
       and (sp.leaves_at is null or sp.leaves_at > v_now + private.avg_game(v_session))
       and not exists (select 1 from public.game_players gp join public.games g on g.id = gp.game_id
                        where g.session_id = v_session and g.status = 'on_court'
                          and gp.player_id = sp.player_id and gp.left_at is null)
     order by sp.games_played + sp.games_offset - sp.carry_bonus, sp.waiting_since, sp.player_id
     limit 1;
  end if;
  perform private.require(v_in is not null, 'Nobody is waiting to come on.');
  perform private.require(exists (
      select 1 from public.session_players where session_id = v_session and player_id = v_in and status = 'play'),
    'The replacement must be in today''s session and set to Play.');
  perform private.require(not exists (
      select 1 from public.game_players gp join public.games g on g.id = gp.game_id
       where g.session_id = v_session and g.status = 'on_court' and gp.player_id = v_in and gp.left_at is null),
    'The replacement is already playing.');

  -- Off: no credit for the partial game.
  update public.game_players set left_at = v_now where game_id = p_game and player_id = p_out;
  -- On: same side and place; a player swapped back in reuses their row.
  insert into public.game_players (game_id, player_id, side, slot, joined_at)
  values (p_game, v_in, v_slot.side, v_slot.slot, v_now)
  on conflict (game_id, player_id) do update
    set side = excluded.side, slot = excluded.slot, joined_at = excluded.joined_at, left_at = null;
  update public.session_players
     set waited_ms = waited_ms + greatest(0, (extract(epoch from (v_now - waiting_since)) * 1000)::bigint),
         waiting_since = null
   where session_id = v_session and player_id = v_in;

  -- The player coming off leaves for today, or sits out the next game.
  if p_then = 'out' then
    perform private.close_presence(v_session, p_out, v_now);
  end if;
  update public.session_players
     set status = p_then, waiting_since = case when p_then = 'rest1' then v_now end
   where session_id = v_session and player_id = p_out;

  perform private.log_event(v_group, v_session, 'player_swapped', jsonb_build_object(
    'game_id', p_game, 'off', p_out, 'on', v_in, 'then', p_then));
  return v_in;
end $$;

------------------------------------------------------------------------------
-- People who run the group
------------------------------------------------------------------------------

create function public.list_members(p_group uuid)
returns table (email text, role text, is_owner boolean, is_me boolean)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require(private.is_staff(p_group), 'Staff only.');
  return query
    select u.email::text, m.role, u.id = g.owner_id, u.id = auth.uid()
      from public.group_members m
      join auth.users u on u.id = m.user_id
      join public.groups g on g.id = m.group_id
     where m.group_id = p_group
     order by (u.id = g.owner_id) desc, u.email;
end $$;

-- Clearer message now that sign-ups are closed: the owner creates the account first.
create or replace function public.set_member(p_group uuid, p_email text, p_role text, p_can_unlock_skill boolean default false)
returns void
language plpgsql security definer set search_path = '' as $$
declare v_user uuid;
begin
  perform private.require(
    exists (select 1 from public.groups where id = p_group and owner_id = auth.uid()),
    'Only the group owner can change who runs the group.');
  select id into v_user from auth.users where lower(email) = lower(trim(p_email));
  perform private.require(v_user is not null,
    'No account with that email. Add them in Supabase under Authentication, Users, first.');
  perform private.require(v_user <> auth.uid(), 'You can''t change your own access.');
  if p_role is null then
    delete from public.group_members where group_id = p_group and user_id = v_user;
    delete from private.skill_unlocks where group_id = p_group and user_id = v_user;
    return;
  end if;
  insert into public.group_members (group_id, user_id, role, can_unlock_skill)
  values (p_group, v_user, p_role, p_can_unlock_skill and p_role = 'admin')
  on conflict (group_id, user_id) do update
    set role = excluded.role, can_unlock_skill = excluded.can_unlock_skill;
end $$;

------------------------------------------------------------------------------
-- Archive a group
------------------------------------------------------------------------------

create function public.set_group_archived(p_group uuid, p_archived boolean)
returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require(
    exists (select 1 from public.groups where id = p_group and owner_id = auth.uid()),
    'Only the group owner can archive a group.');
  perform private.require(not p_archived or not exists (
      select 1 from public.sessions where group_id = p_group and status = 'live'),
    'End the session first.');
  update public.groups set archived_at = case when p_archived then now() end where id = p_group;
end $$;

revoke all on function
  public.undo_finish(bigint), public.swap_player(bigint, bigint, bigint, text),
  public.list_members(uuid), public.set_group_archived(uuid, boolean)
  from public, anon;
grant execute on function
  public.undo_finish(bigint), public.swap_player(bigint, bigint, bigint, text),
  public.list_members(uuid), public.set_group_archived(uuid, boolean)
  to authenticated;
