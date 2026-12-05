-- Fix: ending a session failed on Supabase with "DELETE requires a WHERE clause".
--
-- Supabase blocks DELETE and UPDATE statements without a WHERE clause on API requests
-- (a safety guard), and that applies inside functions the app calls. end_session cleared
-- a scratch table with a bare DELETE. This version computes the balance in one query
-- instead, with no scratch table. The result is the same.

create or replace function public.end_session(p_session bigint)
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
    -- Everyone who played should already have a balance row; make sure.
    insert into public.player_balance (player_id)
    select sp.player_id
      from public.session_players sp join public.players p on p.id = sp.player_id
     where sp.session_id = p_session and not p.is_guest and sp.games_played > 0
    on conflict do nothing;

    -- Fair share minus games played, added to each player's carry-over.
    with share as (
      select sp.player_id, sp.games_played as games,
             (case when v_present > 0 then v_total * sp.present_ms / v_present else v_total / v_count end)
             - sp.games_played as diff
        from public.session_players sp join public.players p on p.id = sp.player_id
       where sp.session_id = p_session and not p.is_guest and sp.games_played > 0)
    update public.player_balance b
       set sessions = b.sessions + 1,
           games = b.games + s.games,
           credit = round(greatest(-3, least(3, b.credit + s.diff)), 1),
           updated_at = v_now
      from share s
     where s.player_id = b.player_id;

    perform private.log_event(v_group, p_session, 'balance_updated', (
      select jsonb_agg(jsonb_build_object('player_id', sp.player_id, 'games', sp.games_played,
               'fair_minus_played', round(
                 (case when v_present > 0 then v_total * sp.present_ms / v_present else v_total / v_count end)
                 - sp.games_played, 2)))
        from public.session_players sp join public.players p on p.id = sp.player_id
       where sp.session_id = p_session and not p.is_guest and sp.games_played > 0));
  end if;

  update public.sessions set status = 'ended', ended_at = v_now where id = p_session;
  -- Guests leave the lists when the session ends, but stay in history.
  update public.players p set active = false
    from public.session_players sp
   where sp.session_id = p_session and sp.player_id = p.id and p.is_guest;

  perform private.log_event(v_group, p_session, 'session_ended', jsonb_build_object(
    'games', (select count(*) from public.games where session_id = p_session and status = 'finished')));
end $$;
