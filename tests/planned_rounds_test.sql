-- Planned rounds: plan follows the court times, games stay even across the plan, rounds
-- start together, re-planning when someone leaves, automatic top-up, a clean end, switching
-- modes, and what the board and the tier code show.
\set QUIET on
\o /dev/null
set client_min_messages = warning;
create or replace function pg_temp.check(p_ok boolean, p_name text) returns void
language plpgsql as $$
begin
  if not coalesce(p_ok, false) then raise exception 'FAIL: %', p_name; end if;
  raise notice 'ok  %', p_name;
end $$;
create or replace function pg_temp.fails(p_sql text) returns boolean
language plpgsql as $$
begin execute p_sql; return false; exception when others then return true; end $$;
create or replace function pg_temp.error_of(p_sql text) returns text
language plpgsql as $$
begin execute p_sql; return null; exception when others then return sqlerrm; end $$;
create temporary table t (k text primary key, v text);
grant all on t to anon, authenticated;
create or replace function pg_temp.sess() returns bigint
language sql as $$ select id from public.sessions where status = 'live' $$;
create or replace function pg_temp.pid(p_name text) returns bigint
language sql as $$ select id from public.players where name = p_name $$;
-- How many games each player has in the plan, plus games already played.
create or replace function pg_temp.planned_spread() returns integer
language sql as $$
  with counts as (
    select sp.player_id,
           sp.games_played + (select count(*) from public.planned_games pg
                               where pg.session_id = sp.session_id and pg.status = 'planned'
                                 and sp.player_id = any (pg.side1 || pg.side2)) as n
      from public.session_players sp where sp.session_id = pg_temp.sess() and sp.status <> 'out')
  select (max(n) - min(n))::integer from counts $$;
create or replace function pg_temp.finish_all() returns void
language sql as $$ select public.finish_game(id) from public.games where session_id = pg_temp.sess() and status = 'on_court' $$;
grant execute on all functions in schema pg_temp to anon, authenticated;
set client_min_messages = notice;

insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-000000000001', 'owner@test.local'),
  ('00000000-0000-0000-0000-000000000002', 'coorg@test.local');

select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000001', false);
set role authenticated;
insert into t values ('g', public.create_group('Rounds Test', 'rounds-test'));
select public.set_member((select v::uuid from t where k = 'g'), 'coorg@test.local', 'co_organizer');
select public.set_tier_code((select v::uuid from t where k = 'g'), 'tier-code-123');
select public.unlock_skill((select v::uuid from t where k = 'g'), 'tier-code-123');
select public.add_player((select v::uuid from t where k = 'g'), n)
  from unnest(array['A1','A2','A3','B1','B2','B3','B4','B5','C1','C2','C3']) n;
select public.set_player_skill(id, left(name, 1), name = 'B5') from public.players;
reset role;

\echo '--- A plan that follows the court times'
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
set role authenticated;
-- Court 1 for 100 min; court 2 opens in 30 min and closes at 90 min. 10-minute rounds.
select public.start_session((select v::uuid from t where k = 'g'), now() + interval '100 minutes',
  jsonb_build_array(
    jsonb_build_object('opens_at', now() - interval '1 minute', 'closes_at', now() + interval '100 minutes'),
    jsonb_build_object('opens_at', now() + interval '30 minutes', 'closes_at', now() + interval '90 minutes')));
insert into t select 'rounds', public.set_plan_mode(pg_temp.sess(), 'rounds', 10::smallint, true);
-- Planning starts a few seconds after the courts open, so the last 10-minute slot that
-- ends exactly at closing time no longer fits: 9 rounds.
select pg_temp.check((select v::int from t where k = 'rounds') = 9, '9 rounds of 10 minutes fit before court 1 closes');
select pg_temp.check((select count(*) from public.planned_games where session_id = pg_temp.sess() and round_no <= 3) = 3,
  'rounds 1-3: one game each, court 2 is not open yet');
select pg_temp.check((select bool_and(c) from (select count(*) = 2 as c from public.planned_games
  where session_id = pg_temp.sess() and round_no between 4 and 8 group by round_no) x),
  'rounds 4-8: both courts');
select pg_temp.check((select count(*) from public.planned_games where session_id = pg_temp.sess() and round_no = 9) = 1,
  'round 9: court 2 closes before it would end');
select pg_temp.check(pg_temp.planned_spread() <= 1, 'everyone''s planned games are within one of each other');
select pg_temp.check((select count(*) from public.games where session_id = pg_temp.sess()) = 0,
  'planning starts no real games');
select pg_temp.check((select auto_fill from public.sessions where id = pg_temp.sess()) = false,
  'planned rounds turn automatic refill off');

\echo '--- Running rounds'
insert into t select 'r1', public.start_round(pg_temp.sess());
select pg_temp.check((select v from t where k = 'r1') = '1'
  and (select count(*) from public.games where session_id = pg_temp.sess() and status = 'on_court') = 1,
  'round 1 starts its game');
select pg_temp.check(pg_temp.error_of($$select public.start_round(pg_temp.sess())$$) = 'Finish the games on court first.',
  'the next round waits for the courts');
select pg_temp.finish_all();
select pg_temp.check((select count(*) from public.games where session_id = pg_temp.sess() and status = 'on_court') = 0,
  'Game finished does not refill in planned rounds');
select pg_temp.check((select bool_and(gp.player_id = any (pg.side1 || pg.side2)) from public.planned_games pg
  join public.game_players gp on gp.game_id = pg.game_id where pg.session_id = pg_temp.sess() and pg.round_no = 1),
  'the game played was the planned one');

\echo '--- Someone leaves: the next round is re-planned'
insert into t select 'r2player', (select (side1)[1] from public.planned_games where session_id = pg_temp.sess() and round_no = 2);
select public.set_player_status(pg_temp.sess(), (select v::bigint from t where k = 'r2player'), 'out');
select public.start_round(pg_temp.sess());
select pg_temp.check(not exists (select 1 from public.game_players gp join public.games g on g.id = gp.game_id
  where g.session_id = pg_temp.sess() and g.status = 'on_court' and gp.player_id = (select v::bigint from t where k = 'r2player')),
  'the player who left is not put on court');
select pg_temp.check(not exists (select 1 from public.planned_games where session_id = pg_temp.sess() and status = 'planned'
  and (select v::bigint from t where k = 'r2player') = any (side1 || side2)), 'and is gone from the rest of the plan');
select pg_temp.finish_all();

\echo '--- Re-plan, plan more, automatic top-up'
select public.replan(pg_temp.sess());
select pg_temp.check(pg_temp.planned_spread() <= 1, 're-planning keeps games even');
-- Play 12 rounds: more than were first planned.
do $$
begin
  for i in 1 .. 12 loop
    perform public.start_round(pg_temp.sess());
    perform pg_temp.finish_all();
  end loop;
end $$;
select pg_temp.check((select max(round_no) from public.planned_games where session_id = pg_temp.sess()) > 12,
  'automatic top-up keeps the plan going past the first 9 rounds');
select pg_temp.check((select count(distinct round_no) from public.planned_games
  where session_id = pg_temp.sess() and status = 'planned') >= 2, 'and keeps at least two rounds ahead');
select pg_temp.check((select max(games_played) - min(games_played) from public.session_players
  where session_id = pg_temp.sess() and status <> 'out') <= 1, 'games played stay within one of each other');

\echo '--- When nothing more fits, the plan ends cleanly'
select public.set_court(pg_temp.sess(), 1::smallint, null, now() + interval '5 minutes', null);
select pg_temp.check(pg_temp.error_of($$select public.set_court(pg_temp.sess(), 2::smallint, null, now() + interval '5 minutes', null)$$)
  = 'A court has to open before it closes.', 'a court cannot close before it opens (clear message)');
select public.close_court(pg_temp.sess(), 2::smallint, 'now');
select pg_temp.check(pg_temp.error_of($$select public.start_round(pg_temp.sess())$$) = 'No more rounds fit before the courts close.',
  'with 5 minutes left and 10-minute rounds: no more rounds');
select pg_temp.check(public.plan_more(pg_temp.sess(), 1) = 0, 'Plan 1 more round adds nothing that would not fit');

\echo '--- Switching to live'
select public.set_court(pg_temp.sess(), 1::smallint, null, now() + interval '60 minutes', null);
select public.set_plan_mode(pg_temp.sess(), 'live');
select pg_temp.check((select auto_fill from public.sessions where id = pg_temp.sess())
  and (select count(*) from public.games where session_id = pg_temp.sess() and status = 'on_court') = 1
  and not exists (select 1 from public.planned_games where session_id = pg_temp.sess() and status = 'planned'),
  'live mode refills straight away and drops the unplayed plan');
select public.set_plan_mode(pg_temp.sess(), 'rounds', 10::smallint, true);
select pg_temp.check((select min(round_no) from public.planned_games where session_id = pg_temp.sess() and status = 'planned')
  > (select max(round_no) from public.planned_games where session_id = pg_temp.sess() and status <> 'planned'),
  'switching back plans after the rounds already played');

\echo '--- What players and the tier code see'
reset role;
insert into t select 'code', join_code from public.groups;
set role anon;
insert into t select 'b', public.get_board((select v from t where k = 'code'))::text;
reset role;
select pg_temp.check(jsonb_array_length((select v::jsonb -> 'plan' -> 'next' from t where k = 'b')) = 2,
  'the board shows the next two rounds');
select pg_temp.check((select v::jsonb -> 'plan' -> 'next' -> 0 -> 'sitting' from t where k = 'b') is not null,
  'with who sits out');
select pg_temp.check((select v !~* '"(tier|flex|mode|style|rating|strength|skill)"|"comp"|"bal"' from t where k = 'b'),
  'the board has no strength or match style');
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
set role authenticated;
select pg_temp.check(pg_temp.fails($$select * from public.get_plan_strength(pg_temp.sess())$$),
  'co-organizer cannot see team strength');
reset role;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000001', false);
set role authenticated;
select pg_temp.check((select count(*) from public.get_plan_strength(pg_temp.sess())) > 0,
  'owner with the tier code unlocked sees team strength');
reset role;
set role anon;
select pg_temp.check(pg_temp.fails($$select public.start_round(1)$$), 'players cannot start rounds');
reset role;

\echo 'ALL PLANNED-ROUNDS TESTS PASSED'
