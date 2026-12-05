-- Court Coordinator: the match engine (v01.7 rules), running in the database.
--
-- fill_court(session, court) chooses who goes on and how they split, then starts the game.
-- It runs here, not on a phone, so tiers and Flex never leave the database: this removes
-- the BR-07 limitation where co-organizer devices held tiers. It returns only a game id.
--
-- The rules (business rules BR-09), in order of weight:
--   who goes on   fewest games first (after carry-over and leveling), then longest wait;
--                 never skip someone with fewer games; don't send 3-4 players from the
--                 same last game back together; keep the four close in level.
--   how they split  even teams; fresh partners; C partners shared evenly between the
--                 A and B groups and within each, Flex players first up to half their
--                 games; fresh opponents.
-- Players with no tier (guests, new players) count as B.

------------------------------------------------------------------------------
-- Leveling: late joiners, guests and returns from Break/Out start level with the
-- fewest games among those waiting, not at zero (BR-09 item 5). Queue only: the
-- week-to-week balance still uses games actually played.
------------------------------------------------------------------------------

alter table public.session_players
  add column games_offset smallint not null default 0 check (games_offset >= 0);

create function private.level_up(p_session bigint, p_player bigint)
returns void
language sql security definer set search_path = '' as $$
  update public.session_players me
     set games_offset = greatest(me.games_offset, coalesce((
           select min(o.games_played + o.games_offset) from public.session_players o
            where o.session_id = p_session and o.player_id <> p_player
              and o.status = 'play' and o.waiting_since is not null), 0)
           - me.games_played)
   where me.session_id = p_session and me.player_id = p_player
$$;

------------------------------------------------------------------------------
-- Partner cost for a pair (BR-09 item 8). hi = the higher-tier player of the pair.
------------------------------------------------------------------------------

create function private.engine_partner_cost(
  p_hi_tier char, p_lo_tier char, p_hi_flex boolean,
  p_hi_carry numeric, p_hi_games numeric,
  p_carry_a numeric, p_carry_b numeric, p_carry_flex numeric)
returns numeric
language plpgsql immutable set search_path = '' as $$
declare
  v_own numeric;
  v_other numeric;
begin
  if p_hi_tier = p_lo_tier then
    return 0;
  end if;
  if p_lo_tier <> 'C' then
    return case when p_hi_flex then 0 else 2 end;          -- A with B: small nudge toward same-level pairs
  end if;
  -- A C player's partner. Flex players go first while under half their games with a C partner.
  if p_hi_flex and (p_hi_carry + 1) / (p_hi_games + 1) <= 0.5 then
    return 40 * greatest(0, p_hi_carry - p_carry_flex);
  end if;
  v_own   := case p_hi_tier when 'A' then p_carry_a else p_carry_b end;
  v_other := case p_hi_tier when 'A' then p_carry_b else p_carry_a end;
  return 4
       + 40 * greatest(0, p_hi_carry - v_own)                               -- even within the group
       + 60 * greatest(0, v_own - v_other + case p_hi_tier when 'A' then 0.5 else 0 end);  -- even between A and B
end $$;

------------------------------------------------------------------------------
-- Choose the players and sides for the next game.
------------------------------------------------------------------------------

create function private.engine_pick(p_session bigint, out side1 bigint[], out side2 bigint[])
language plpgsql stable security definer set search_path = '' as $$
declare
  v_pps       integer;
  v_mode      text;
  v_avg       interval;
  v_planned   timestamptz;
  v_last_call boolean;
  q_id        bigint[];
  q_eff       integer[];
  n           integer;
  v_tier      jsonb;   -- player -> 'A'/'B'/'C'
  v_flex      jsonb;   -- player -> true
  v_pc        jsonb;   -- "a-b" -> times partnered this session
  v_oc        jsonb;   -- "a-b" -> times opposed this session
  v_games     jsonb;   -- player -> games this session (finished or on court)
  v_carry     jsonb;   -- player -> games with a C partner this session
  v_last      jsonb;   -- player -> id of their latest game
  v_carry_a   numeric;
  v_carry_b   numeric;
  v_carry_f   numeric;
  i1 int; i2 int; i3 int; i4 int; sx int; w int;
  four        bigint[];
  idx         integer[];
  pairs       integer[][] := array[[1,2,3,4],[1,3,2,4],[1,4,2,3]];
  t1 bigint[]; t2 bigint[];
  sel numeric; split numeric; best_split numeric; total numeric; best numeric;
  best1 bigint[]; best2 bigint[]; b1 bigint[]; b2 bigint[];
  tv integer[]; m integer; skipped integer;
begin
  select f.players_per_side, coalesce(ss.mode, 'bal'), s.planned_end_at
    into v_pps, v_mode, v_planned
    from public.sessions s
    join public.formats f on f.code = s.format_code
    left join private.session_style ss on ss.session_id = s.id
   where s.id = p_session and s.status = 'live';
  if v_pps is null then
    return;
  end if;

  select coalesce(avg(ended_at - started_at), interval '8 minutes') into v_avg
    from public.games where session_id = p_session and status = 'finished';
  v_last_call := v_planned is not null and v_planned - now() < v_avg;

  -- The queue: set to Play, waiting, not on court, not leaving before a game would end.
  select array_agg(player_id order by eff, waiting_since, player_id),
         array_agg(eff order by eff, waiting_since, player_id)
    into q_id, q_eff
    from (
      select sp.player_id, sp.waiting_since,
             sp.games_played + sp.games_offset - sp.carry_bonus as eff
        from public.session_players sp
       where sp.session_id = p_session and sp.status = 'play' and sp.waiting_since is not null
         and (sp.leaves_at is null or sp.leaves_at > now() + v_avg)
         and not exists (
               select 1 from public.game_players gp join public.games g on g.id = gp.game_id
                where g.session_id = p_session and g.status = 'on_court'
                  and gp.player_id = sp.player_id and gp.left_at is null)
       order by eff, sp.waiting_since, sp.player_id
       limit 6) q;
  n := coalesce(cardinality(q_id), 0);
  if n < v_pps * 2 then
    return;
  end if;

  -- Other formats: first in the queue, sides mixed by queue order. Tuned engines come later.
  if v_pps <> 2 then
    for i1 in 1 .. v_pps * 2 loop
      if i1 % 4 in (1, 0) then side1 := side1 || q_id[i1]; else side2 := side2 || q_id[i1]; end if;
    end loop;
    return;
  end if;

  -- What this session has done so far, as lookups.
  select coalesce(jsonb_object_agg(sp.player_id::text, coalesce(ps.tier, 'B')), '{}'),
         coalesce(jsonb_object_agg(sp.player_id::text, true) filter (where ps.flex), '{}')
    into v_tier, v_flex
    from public.session_players sp
    left join private.player_skill ps on ps.player_id = sp.player_id
   where sp.session_id = p_session;

  with lineup as (
    select gp.game_id, gp.player_id, gp.side, g.started_at, g.seq
      from public.game_players gp join public.games g on g.id = gp.game_id
     where g.session_id = p_session and g.status <> 'void' and gp.left_at is null)
  select
    (select coalesce(jsonb_object_agg(pair_key, cnt), '{}') from (
       select a.player_id || '-' || b.player_id as pair_key, count(*) as cnt
         from lineup a join lineup b on a.game_id = b.game_id and a.side = b.side and a.player_id < b.player_id
        group by 1) x),
    (select coalesce(jsonb_object_agg(pair_key, cnt), '{}') from (
       select a.player_id || '-' || b.player_id as pair_key, count(*) as cnt
         from lineup a join lineup b on a.game_id = b.game_id and a.side <> b.side and a.player_id < b.player_id
        group by 1) x),
    (select coalesce(jsonb_object_agg(player_id::text, cnt), '{}') from (
       select player_id, count(distinct game_id) as cnt from lineup group by player_id) x),
    (select coalesce(jsonb_object_agg(player_id::text, cnt), '{}') from (
       select a.player_id, count(*) as cnt
         from lineup a join lineup b on a.game_id = b.game_id and a.side = b.side and a.player_id <> b.player_id
        where v_tier ->> b.player_id::text = 'C'
        group by a.player_id) x),
    (select coalesce(jsonb_object_agg(player_id::text, game_id), '{}') from (
       select distinct on (player_id) player_id, game_id from lineup order by player_id, seq desc) x)
  into v_pc, v_oc, v_games, v_carry, v_last;

  -- Group averages of C partners so far, over players here today (not Out).
  select coalesce(avg(coalesce((v_carry ->> sp.player_id::text)::numeric, 0))
                    filter (where v_tier ->> sp.player_id::text = 'A' and not coalesce((v_flex ->> sp.player_id::text)::boolean, false)), 0),
         coalesce(avg(coalesce((v_carry ->> sp.player_id::text)::numeric, 0))
                    filter (where v_tier ->> sp.player_id::text = 'B' and not coalesce((v_flex ->> sp.player_id::text)::boolean, false)), 0),
         coalesce(avg(coalesce((v_carry ->> sp.player_id::text)::numeric, 0))
                    filter (where v_tier ->> sp.player_id::text <> 'C' and coalesce((v_flex ->> sp.player_id::text)::boolean, false)), 0)
    into v_carry_a, v_carry_b, v_carry_f
    from public.session_players sp
   where sp.session_id = p_session and sp.status <> 'out';

  -- Try every four from the queue window, and every way to split each four.
  for i1 in 1 .. n - 3 loop
   for i2 in i1 + 1 .. n - 2 loop
    for i3 in i2 + 1 .. n - 1 loop
     for i4 in i3 + 1 .. n loop
      idx  := array[i1, i2, i3, i4];
      four := array[q_id[i1], q_id[i2], q_id[i3], q_id[i4]];

      -- Who goes on: queue position, skipping, same last game, level spread.
      sel := ((i1 - 1) + (i2 - 1) + (i3 - 1) + (i4 - 1) - 6) * 5;
      skipped := 0;
      for w in 1 .. n loop
        if not (w = any (idx)) and q_eff[w] < greatest(q_eff[i1], q_eff[i2], q_eff[i3], q_eff[i4]) then
          skipped := skipped + 1;
        end if;
      end loop;
      sel := sel + skipped * 40 * case when v_last_call then 10 else 1 end;

      select coalesce(max(cnt), 0) into m from (
        select count(*) as cnt from unnest(four) p
         where v_last ? p::text group by v_last ->> p::text) x;
      sel := sel + case m when 2 then 12 when 3 then 160 when 4 then 420 else 0 end;

      tv := array(select case v_tier ->> p::text when 'A' then 3 when 'C' then 1 else 2 end from unnest(four) p);
      sel := sel + power((select max(x) - min(x) from unnest(tv) x), 2) * case v_mode when 'comp' then 8 else 3 end;

      -- How they split: even teams, fresh partners, C partners shared, fresh opponents.
      best_split := null;
      for sx in 1 .. 3 loop
        t1 := array[four[pairs[sx][1]], four[pairs[sx][2]]];
        t2 := array[four[pairs[sx][3]], four[pairs[sx][4]]];
        split := 10 * power(
                   (tv[pairs[sx][1]] + tv[pairs[sx][2]]) - (tv[pairs[sx][3]] + tv[pairs[sx][4]]), 2);
        split := split
          + 6 * power(coalesce((v_pc ->> (least(t1[1], t1[2]) || '-' || greatest(t1[1], t1[2])))::numeric, 0), 2)
          + 6 * power(coalesce((v_pc ->> (least(t2[1], t2[2]) || '-' || greatest(t2[1], t2[2])))::numeric, 0), 2)
          + private.engine_pair_cost(t1, v_tier, v_flex, v_carry, v_games, v_carry_a, v_carry_b, v_carry_f)
          + private.engine_pair_cost(t2, v_tier, v_flex, v_carry, v_games, v_carry_a, v_carry_b, v_carry_f)
          + 1.5 * (
              coalesce((v_oc ->> (least(t1[1], t2[1]) || '-' || greatest(t1[1], t2[1])))::numeric, 0)
            + coalesce((v_oc ->> (least(t1[1], t2[2]) || '-' || greatest(t1[1], t2[2])))::numeric, 0)
            + coalesce((v_oc ->> (least(t1[2], t2[1]) || '-' || greatest(t1[2], t2[1])))::numeric, 0)
            + coalesce((v_oc ->> (least(t1[2], t2[2]) || '-' || greatest(t1[2], t2[2])))::numeric, 0));
        if best_split is null or split < best_split then
          best_split := split; b1 := t1; b2 := t2;
        end if;
      end loop;

      total := sel + best_split;
      if best is null or total < best then
        best := total; best1 := b1; best2 := b2;
      end if;
     end loop;
    end loop;
   end loop;
  end loop;

  side1 := best1;
  side2 := best2;
end $$;

-- Partner cost for a pair, looking up tiers, Flex and counts.
create function private.engine_pair_cost(
  p_pair bigint[], p_tier jsonb, p_flex jsonb, p_carry jsonb, p_games jsonb,
  p_carry_a numeric, p_carry_b numeric, p_carry_f numeric)
returns numeric
language plpgsql immutable set search_path = '' as $$
declare
  a text := p_pair[1]::text;
  b text := p_pair[2]::text;
  hi text;
  lo text;
  rank_a integer := case p_tier ->> a when 'A' then 3 when 'C' then 1 else 2 end;
  rank_b integer := case p_tier ->> b when 'A' then 3 when 'C' then 1 else 2 end;
begin
  if rank_a >= rank_b then hi := a; lo := b; else hi := b; lo := a; end if;
  return private.engine_partner_cost(
    coalesce(p_tier ->> hi, 'B'), coalesce(p_tier ->> lo, 'B'),
    coalesce((p_flex ->> hi)::boolean, false),
    coalesce((p_carry ->> hi)::numeric, 0), coalesce((p_games ->> hi)::numeric, 0),
    p_carry_a, p_carry_b, p_carry_f);
end $$;

------------------------------------------------------------------------------
-- Fill a court: staff call this; it picks, starts the game, and returns only its id.
------------------------------------------------------------------------------

create function public.fill_court(p_session bigint, p_court smallint)
returns bigint
language plpgsql security definer set search_path = '' as $$
declare
  v_group uuid := private.group_of_session(p_session);
  v_pick  record;
begin
  perform private.require(private.is_staff(v_group), 'Staff only.');
  select * into v_pick from private.engine_pick(p_session);
  perform private.require(v_pick.side1 is not null, 'Not enough players waiting.');
  return public.start_game(p_session, p_court, v_pick.side1, v_pick.side2);
end $$;

------------------------------------------------------------------------------
-- Queue leveling in the existing functions, and the board's Next up order
------------------------------------------------------------------------------

create or replace function public.set_player_status(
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
    -- Back from Break or Out: present again, level with the fewest games among those
    -- waiting, and behind everyone already waiting with that count (BR-09 item 5).
    update public.session_players
       set present_since = coalesce(present_since, now()), waiting_since = now()
     where session_id = p_session and player_id = p_player;
    perform private.level_up(p_session, p_player);
  end if;

  update public.session_players
     set status = p_status, leaves_at = p_leaves_at
   where session_id = p_session and player_id = p_player;

  perform private.log_event(v_group, p_session, 'player_status_changed', jsonb_build_object(
    'player_id', p_player, 'from', v_old, 'to', p_status, 'leaves_at', p_leaves_at));
end $$;

create or replace function public.join_session(p_session bigint, p_player bigint)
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
  -- Late joiners start level with the lowest games count, not zero (BR-09 item 5).
  perform private.level_up(p_session, p_player);
  perform private.log_event(v_group, p_session, 'player_joined',
    jsonb_build_object('player_id', p_player, 'guest', false));
end $$;

create or replace function public.add_guest(p_session bigint, p_name text)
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
  perform private.level_up(p_session, v_player);
  perform private.log_event(v_group, p_session, 'player_joined',
    jsonb_build_object('player_id', v_player, 'guest', true));
  return v_player;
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

revoke all on function
  private.level_up(bigint, bigint),
  private.engine_partner_cost(char, char, boolean, numeric, numeric, numeric, numeric, numeric),
  private.engine_pair_cost(bigint[], jsonb, jsonb, jsonb, jsonb, numeric, numeric, numeric),
  private.engine_pick(bigint)
from public, anon, authenticated;
revoke all on function public.fill_court(bigint, smallint) from public, anon;
grant execute on function public.fill_court(bigint, smallint) to authenticated;
