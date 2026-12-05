-- Access-rule tests for the business rules. Run on a fresh database after the shim and
-- migrations:  psql -v ON_ERROR_STOP=1 -f tests/access_rules_test.sql
-- Any failed check stops the run with "FAIL: ...".

\set QUIET on
\o /dev/null
set client_min_messages = warning;

create or replace function pg_temp.check(p_ok boolean, p_name text) returns void
language plpgsql as $$
begin
  if not coalesce(p_ok, false) then raise exception 'FAIL: %', p_name; end if;
  raise notice 'ok  %', p_name;
end $$;

-- Run p_sql and report whether it raised an error.
create or replace function pg_temp.fails(p_sql text) returns boolean
language plpgsql as $$
begin
  execute p_sql;
  return false;
exception when others then
  return true;
end $$;

grant execute on all functions in schema pg_temp to anon, authenticated;
set client_min_messages = notice;

-- Test people
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-000000000001', 'owner@test.local'),
  ('00000000-0000-0000-0000-000000000002', 'coorg@test.local'),
  ('00000000-0000-0000-0000-000000000003', 'admin2@test.local'),
  ('00000000-0000-0000-0000-000000000004', 'stranger@test.local');

create temporary table t (k text primary key, v text);
grant all on t to anon, authenticated;

\echo '--- Owner sets up the group'
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000001', false);
set role authenticated;
insert into t values ('group', public.create_group('Test Doubles', 'test-doubles'));
select public.set_member((select v::uuid from t where k = 'group'), 'coorg@test.local', 'co_organizer');
select public.set_member((select v::uuid from t where k = 'group'), 'admin2@test.local', 'admin', false);
select public.add_player((select v::uuid from t where k = 'group'), n)
  from unnest(array['Ann','Ben','Cal','Dee','Eve','Fay','Gus','Hal','Ivy','Jon']) n;
select public.set_tier_code((select v::uuid from t where k = 'group'), 'tier-code-123');
select pg_temp.check((select count(*) from public.players) = 10, 'owner sees the 10 players');

\echo '--- Skill data needs the tier code, even for the owner (BR-02, BR-03)'
select pg_temp.check(pg_temp.fails($$select * from public.get_skill((select v::uuid from t where k='group'))$$),
  'owner cannot read tiers before unlocking');
select pg_temp.check(not public.unlock_skill((select v::uuid from t where k = 'group'), 'wrong-code'),
  'wrong tier code is refused');
select pg_temp.check(public.unlock_skill((select v::uuid from t where k = 'group'), 'tier-code-123'),
  'right tier code unlocks');
select public.set_player_skill(p.id, (array['A','B','C'])[1 + (p.id % 3)::int], p.name = 'Ann')
  from public.players p;
select pg_temp.check((select count(*) from public.get_skill((select v::uuid from t where k = 'group'))) = 10,
  'unlocked owner reads 10 tiers');
select public.set_match_style((select v::uuid from t where k = 'group'), 'comp');
select pg_temp.check(public.get_match_style((select v::uuid from t where k = 'group')) = 'comp',
  'unlocked owner reads match style');
select public.lock_skill((select v::uuid from t where k = 'group'));
select pg_temp.check(pg_temp.fails($$select * from public.get_skill((select v::uuid from t where k='group'))$$),
  'Hide tiers locks again');
select pg_temp.check(pg_temp.fails($$select * from private.player_skill$$),
  'private skill table is not readable directly');
reset role;

\echo '--- A second admin without tier-code permission (BR-02)'
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000003', false);
set role authenticated;
select pg_temp.check(not public.unlock_skill((select v::uuid from t where k = 'group'), 'tier-code-123'),
  'admin without permission cannot unlock even with the right code');
select pg_temp.check(pg_temp.fails($$select * from public.get_skill((select v::uuid from t where k='group'))$$),
  'admin without permission cannot read tiers');
select pg_temp.check(pg_temp.fails($$select public.get_match_style((select v::uuid from t where k='group'))$$),
  'admin without permission cannot read match style');
select pg_temp.check(pg_temp.fails($$select public.set_tier_code((select v::uuid from t where k='group'), 'newcode99', 'tier-code-123')$$),
  'admin without permission cannot change the tier code');
select pg_temp.check((select public.add_player((select v::uuid from t where k = 'group'), 'Kim')) is not null,
  'admin can add a player');
reset role;

\echo '--- Co-organizer runs courts but not the roster (BR-07)'
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
set role authenticated;
select pg_temp.check(pg_temp.fails($$select public.add_player((select v::uuid from t where k='group'), 'Lee')$$),
  'co-organizer cannot add to the roster');
select pg_temp.check(pg_temp.fails($$update public.players set name = 'X'$$),
  'co-organizer cannot write tables directly');
select pg_temp.check(pg_temp.fails($$select private.log_event((select v::uuid from t where k='group'), null, 'legacy_import')$$),
  'co-organizer cannot write the event log');
select pg_temp.check(not public.unlock_skill((select v::uuid from t where k = 'group'), 'tier-code-123'),
  'co-organizer cannot unlock tiers');
insert into t values ('session', public.start_session((select v::uuid from t where k = 'group')));
-- Fill by hand in these checks (automatic refill has its own tests).
select public.set_auto_fill((select v::bigint from t where k = 'session'), false);
select pg_temp.check((select count(*) from public.session_players) = 11, 'all 11 active players join the session');
select pg_temp.check((select court_count from public.sessions) = 2, 'session gets 2 courts');
select pg_temp.check((select format_code from public.sessions) = 'badminton-doubles', 'session records its format');

insert into t select 'g1', public.start_game((select v::bigint from t where k = 'session'), 1::smallint,
  array[(select id from public.players where name='Ann'), (select id from public.players where name='Ben')], array[(select id from public.players where name='Cal'), (select id from public.players where name='Dee')]);
select pg_temp.check(pg_temp.fails($$select public.start_game((select v::bigint from t where k='session'), 2::smallint,
  array[(select id from public.players where name='Ann'), (select id from public.players where name='Eve')], array[(select id from public.players where name='Fay'), (select id from public.players where name='Gus')])$$),
  'a player already on court cannot start another game');
select pg_temp.check(pg_temp.fails($$select public.start_game((select v::bigint from t where k='session'), 3::smallint,
  array[(select id from public.players where name='Eve'), (select id from public.players where name='Fay')], array[(select id from public.players where name='Gus'), (select id from public.players where name='Hal')])$$),
  'no court 3 in a 2-court session');
select public.set_player_status((select v::bigint from t where k = 'session'),
  (select id from public.players where name = 'Ivy'), 'rest1');
select pg_temp.check(pg_temp.fails($$select public.start_game((select v::bigint from t where k='session'), 2::smallint,
  array[(select id from public.players where name='Eve')], array[(select id from public.players where name='Fay')])$$),
  'doubles refuses a singles line-up');
insert into t select 'g2', public.start_game((select v::bigint from t where k = 'session'), 2::smallint,
  array[(select id from public.players where name='Eve'), (select id from public.players where name='Fay')], array[(select id from public.players where name='Gus'), (select id from public.players where name='Hal')]);
select pg_temp.check((select sp.status from public.session_players sp join public.players p on p.id = sp.player_id
  where p.name = 'Ivy') = 'play', 'Rest 1 returns to Play after one game starts without them');
select public.set_player_status((select v::bigint from t where k = 'session'),
  (select id from public.players where name = 'Jon'), 'break');
select pg_temp.check((select present_since is null from public.session_players sp join public.players p on p.id = sp.player_id
  where p.name = 'Jon'), 'Break stops the time-present clock');
select pg_temp.check(pg_temp.fails($$select public.finish_game((select v::bigint from t where k='g1'), '[[1,0]]')$$),
  'a 1-0 score is refused for badminton');
select pg_temp.check(pg_temp.fails($$select public.finish_game((select v::bigint from t where k='g1'), '[[21,17],[21,10]]')$$),
  'badminton doubles is one set here');
select public.finish_game((select v::bigint from t where k = 'g1'), '[[21,17]]');
select public.finish_game((select v::bigint from t where k = 'g2'));
select pg_temp.check((select sum(games_played) from public.session_players) = 8, '8 player-games recorded');
reset role;

\echo '--- Another sport: a table tennis singles group'
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000004', false);
set role authenticated;
insert into t values ('tt', public.create_group('Lunch Table Tennis', 'lunch-tt', 'table-tennis-singles'));
select public.add_player((select v::uuid from t where k = 'tt'), n) from unnest(array['Pia','Quin','Rio']) n;
insert into t values ('tts', public.start_session((select v::uuid from t where k = 'tt')));
select pg_temp.check((select court_count from public.sessions where id = (select v::bigint from t where k = 'tts')) = 1,
  '3 singles players get 1 table');
select pg_temp.check(pg_temp.fails($$select public.start_game((select v::bigint from t where k='tts'), 1::smallint,
  array[(select id from public.players where name='Pia'), (select id from public.players where name='Quin')],
  array[(select id from public.players where name='Rio')])$$),
  'singles refuses two on one side');
insert into t select 'ttg', public.start_game((select v::bigint from t where k = 'tts'), 1::smallint,
  array[(select id from public.players where name='Pia')], array[(select id from public.players where name='Quin')]);
select public.finish_game((select v::bigint from t where k = 'ttg'), '[[11,7],[9,11],[11,5]]');
select pg_temp.check((select count(*) from public.game_scores where game_id = (select v::bigint from t where k = 'ttg')) = 6,
  'a best-of-3 table tennis score is stored per set');
select pg_temp.check((select count(*) from public.players) = 3, 'the table tennis owner sees only their own group');
reset role;
insert into t select 'ttcode', join_code from public.groups where slug = 'lunch-tt';
set role anon;
select pg_temp.check((public.get_board((select v from t where k = 'ttcode')) -> 'format' ->> 'venue_word') = 'table',
  'the board uses the sport''s own word: table');
reset role;

\echo '--- Someone outside the group sees nothing'
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000004', false);
set role authenticated;
select pg_temp.check((select count(*) from public.players where group_id = (select v::uuid from t where k = 'group')) = 0,
  'stranger sees no players of the badminton group');
select pg_temp.check((select count(*) from public.games g join public.sessions s on s.id = g.session_id
  where s.group_id = (select v::uuid from t where k = 'group')) = 0, 'stranger sees no games of the badminton group');
select pg_temp.check(pg_temp.fails($$select public.start_session((select v::uuid from t where k='group'))$$),
  'stranger cannot start a session');
reset role;

\echo '--- Players: the board only, with no skill information (BR-01, BR-06, BR-08)'
select set_config('request.jwt.claim.sub', '', false);
set role anon;
select pg_temp.check(pg_temp.fails($$select * from public.players$$), 'players cannot read tables');
select pg_temp.check(pg_temp.fails($$select public.start_session((select v::uuid from t where k='group'))$$),
  'players cannot start a session');
select pg_temp.check(public.get_board('not-a-code') is null, 'a wrong link shows nothing');
reset role;
insert into t select 'code', join_code from public.groups where slug = 'test-doubles';
set role anon;
insert into t select 'board', public.get_board((select v from t where k = 'code'))::text;
select pg_temp.check(jsonb_array_length((select v::jsonb -> 'courts' from t where k = 'board')) = 2
  and (select v::jsonb -> 'courts' -> 0 -> 'sides' from t where k = 'board') = 'null'::jsonb, 'board shows both courts, empty');
select pg_temp.check(jsonb_array_length((select v::jsonb -> 'fairness' from t where k = 'board')) = 11,
  'board fairness table lists the 11 players');
select pg_temp.check(jsonb_array_length((select v::jsonb -> 'recent_results' from t where k = 'board')) = 1,
  'board shows the scored game');
select pg_temp.check((select v !~* '"(tier|flex|mode|style|rating|strength|skill)"|"comp"|"bal"' from t where k = 'board'),
  'board carries no skill keys or match style');
reset role;

\echo '--- Ending the session updates week-to-week balance'
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
set role authenticated;
select public.end_session((select v::bigint from t where k = 'session'));
select pg_temp.check((select count(*) from public.player_balance where sessions = 1) = 8,
  'balance counts a session for the 8 who played');
select pg_temp.check((select abs(sum(credit)) < 0.6 from public.player_balance where sessions = 1),
  'carry-over credits roughly cancel out');
reset role;

\echo '--- Expired unlock and the append-only log'
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000001', false);
set role authenticated;
select public.unlock_skill((select v::uuid from t where k = 'group'), 'tier-code-123');
reset role;
update private.skill_unlocks set expires_at = now() - interval '1 minute';
set role authenticated;
select pg_temp.check(pg_temp.fails($$select * from public.get_skill((select v::uuid from t where k='group'))$$),
  'an expired unlock no longer shows tiers');
reset role;
select pg_temp.check(pg_temp.fails($$update private.event_log set event_type = 'legacy_import'$$),
  'event log cannot be edited, even by the database owner');
select pg_temp.check(pg_temp.fails($$delete from private.event_log$$),
  'event log cannot be deleted');
select pg_temp.check((select count(*) from private.event_log) >= 20, 'every change was logged');
select pg_temp.check(not exists (select 1 from private.event_log where event_type = 'skill_changed' and session_id is not null),
  'skill changes are logged outside sessions');

\echo '--- Tier-code status reveals no skill data'
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
set role authenticated;
select pg_temp.check(public.skill_status((select v::uuid from t where k = 'group')) = '{"can_unlock": false}'::jsonb,
  'co-organizer is told only that they cannot unlock');
reset role;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000003', false);
set role authenticated;
select pg_temp.check(public.skill_status((select v::uuid from t where k = 'group')) = '{"can_unlock": false}'::jsonb,
  'admin without tier permission is told the same');
reset role;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000001', false);
set role authenticated;
select public.lock_skill((select v::uuid from t where k = 'group'));
select pg_temp.check((public.skill_status((select v::uuid from t where k = 'group')) ->> 'code_set')::boolean
  and public.skill_status((select v::uuid from t where k = 'group')) ->> 'unlocked_until' is null,
  'owner sees a code is set and tiers are locked');
select pg_temp.check(public.skill_status((select v::uuid from t where k = 'group'))::text !~* 'tier-code|"tier"|"flex"|"mode"',
  'status carries no code, tiers, Flex or match style');
reset role;
set role anon;
select pg_temp.check(pg_temp.fails($$select public.skill_status((select v::uuid from t where k='group'))$$),
  'players cannot call it');
reset role;

\echo 'ALL ACCESS-RULE TESTS PASSED'
