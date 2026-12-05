-- Match engine tests: balanced splits, Flex first, fewest games first, leveling,
-- and a full simulated session checked against the v01.7 targets.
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
grant execute on all functions in schema pg_temp to anon, authenticated;
set client_min_messages = notice;

insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-000000000001', 'owner@test.local'),
  ('00000000-0000-0000-0000-000000000002', 'coorg@test.local');

-- Who's in the group, with made-up names and tiers.
create temporary table t (k text primary key, v text);
grant all on t to authenticated;
create or replace function pg_temp.pid(p_name text) returns bigint
language sql as $$ select id from public.players where name = p_name and not is_guest $$;
create or replace function pg_temp.sess() returns bigint
language sql as $$ select id from public.sessions where status = 'live' $$;
create or replace function pg_temp.names(p_game bigint, p_side int) returns text
language sql as $$
  select string_agg(p.name, '+' order by p.name) from public.game_players gp
    join public.players p on p.id = gp.player_id where gp.game_id = p_game and gp.side = p_side $$;
grant execute on all functions in schema pg_temp to authenticated;

select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000001', false);
set role authenticated;
insert into t values ('g', public.create_group('Engine Test', 'engine-test'));
select public.set_member((select v::uuid from t where k = 'g'), 'coorg@test.local', 'co_organizer');
select public.set_tier_code((select v::uuid from t where k = 'g'), 'tier-code-123');
select public.unlock_skill((select v::uuid from t where k = 'g'), 'tier-code-123');
select public.add_player((select v::uuid from t where k = 'g'), n)
  from unnest(array['A1','A2','A3','B1','B2','B3','B4','B5','C1','C2','C3']) n;
select public.set_player_skill(id, left(name, 1), name = 'B5') from public.players;
-- Start with only four active, for the small checks.
select public.update_player(id, null, name in ('A1','A2','C1','C2')) from public.players;
reset role;

\echo '--- Even teams'
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
set role authenticated;
insert into t values ('s1', public.start_session((select v::uuid from t where k = 'g')));
insert into t select 'g1', public.fill_court(pg_temp.sess(), 1::smallint);
select pg_temp.check(pg_temp.names((select v::bigint from t where k = 'g1'), 1) in ('A1+C1','A1+C2','A2+C1','A2+C2'),
  'A, A, C, C splits into A+C vs A+C');
select pg_temp.check(pg_temp.fails($$select * from public.get_skill((select v::uuid from t where k='g'))$$),
  'co-organizer fills courts without being able to read tiers');
select public.void_game((select v::bigint from t where k = 'g1'));
select public.end_session(pg_temp.sess());
reset role;

\echo '--- Flex partners the C player first'
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000001', false);
set role authenticated;
select public.update_player(id, null, name in ('B1','B2','B5','C1')) from public.players;
reset role;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
set role authenticated;
select public.start_session((select v::uuid from t where k = 'g'));
insert into t select 'g2', public.fill_court(pg_temp.sess(), 1::smallint);
select pg_temp.check(
  pg_temp.names((select v::bigint from t where k = 'g2'), 1) = 'B5+C1'
  or pg_temp.names((select v::bigint from t where k = 'g2'), 2) = 'B5+C1',
  'C1 is paired with B5, the Flex player');
select public.void_game((select v::bigint from t where k = 'g2'));
select public.end_session(pg_temp.sess());
reset role;

\echo '--- Fewest games first, and late joiners start level'
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000001', false);
set role authenticated;
select public.update_player(id, null, name in ('A1','A2','B1','B2','C1','C2')) from public.players;
reset role;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
set role authenticated;
select public.start_session((select v::uuid from t where k = 'g'));
insert into t select 'g3', public.fill_court(pg_temp.sess(), 1::smallint);
select public.finish_game((select v::bigint from t where k = 'g3'));
insert into t select 'g4', public.fill_court(pg_temp.sess(), 1::smallint);
select pg_temp.check((select count(*) from public.game_players gp join public.session_players sp
    on sp.player_id = gp.player_id and sp.session_id = pg_temp.sess()
  where gp.game_id = (select v::bigint from t where k = 'g4') and sp.games_played = 0) = 2,
  'the two who sat out go on next');
select public.join_session(pg_temp.sess(), pg_temp.pid('B3'));
select pg_temp.check((select games_played + games_offset from public.session_players
  where session_id = pg_temp.sess() and player_id = pg_temp.pid('B3')) = 1,
  'a late joiner starts level with the fewest games, not at zero');
select public.finish_game((select v::bigint from t where k = 'g4'));
select public.end_session(pg_temp.sess());
reset role;

\echo '--- Full session: 11 players, 2 courts, 26 games'
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000001', false);
set role authenticated;
select public.update_player(id, null, true) from public.players;
-- Fresh balance so the earlier checks don't tilt the queue.
reset role;
update public.player_balance set credit = 0;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
set role authenticated;
select public.start_session((select v::uuid from t where k = 'g'));
select public.fill_court(pg_temp.sess(), 1::smallint);
select public.fill_court(pg_temp.sess(), 2::smallint);
select public.finish_game((select id from public.games where session_id = pg_temp.sess() and status = 'on_court' and court_no = 1), '[[21,15]]');
select public.fill_court(pg_temp.sess(), 1::smallint);
select public.finish_game((select id from public.games where session_id = pg_temp.sess() and status = 'on_court' and court_no = 2), '[[21,15]]');
select public.fill_court(pg_temp.sess(), 2::smallint);
select public.finish_game((select id from public.games where session_id = pg_temp.sess() and status = 'on_court' and court_no = 1), '[[21,15]]');
select public.fill_court(pg_temp.sess(), 1::smallint);
select public.finish_game((select id from public.games where session_id = pg_temp.sess() and status = 'on_court' and court_no = 2), '[[21,15]]');
select public.fill_court(pg_temp.sess(), 2::smallint);
select public.finish_game((select id from public.games where session_id = pg_temp.sess() and status = 'on_court' and court_no = 1), '[[21,15]]');
select public.fill_court(pg_temp.sess(), 1::smallint);
select public.finish_game((select id from public.games where session_id = pg_temp.sess() and status = 'on_court' and court_no = 2), '[[21,15]]');
select public.fill_court(pg_temp.sess(), 2::smallint);
select public.finish_game((select id from public.games where session_id = pg_temp.sess() and status = 'on_court' and court_no = 1), '[[21,15]]');
select public.fill_court(pg_temp.sess(), 1::smallint);
select public.finish_game((select id from public.games where session_id = pg_temp.sess() and status = 'on_court' and court_no = 2), '[[21,15]]');
select public.fill_court(pg_temp.sess(), 2::smallint);
select public.finish_game((select id from public.games where session_id = pg_temp.sess() and status = 'on_court' and court_no = 1), '[[21,15]]');
select public.fill_court(pg_temp.sess(), 1::smallint);
select public.finish_game((select id from public.games where session_id = pg_temp.sess() and status = 'on_court' and court_no = 2), '[[21,15]]');
select public.fill_court(pg_temp.sess(), 2::smallint);
select public.finish_game((select id from public.games where session_id = pg_temp.sess() and status = 'on_court' and court_no = 1), '[[21,15]]');
select public.fill_court(pg_temp.sess(), 1::smallint);
select public.finish_game((select id from public.games where session_id = pg_temp.sess() and status = 'on_court' and court_no = 2), '[[21,15]]');
select public.fill_court(pg_temp.sess(), 2::smallint);
select public.finish_game((select id from public.games where session_id = pg_temp.sess() and status = 'on_court' and court_no = 1), '[[21,15]]');
select public.fill_court(pg_temp.sess(), 1::smallint);
select public.finish_game((select id from public.games where session_id = pg_temp.sess() and status = 'on_court' and court_no = 2), '[[21,15]]');
select public.fill_court(pg_temp.sess(), 2::smallint);
select public.finish_game((select id from public.games where session_id = pg_temp.sess() and status = 'on_court' and court_no = 1), '[[21,15]]');
select public.fill_court(pg_temp.sess(), 1::smallint);
select public.finish_game((select id from public.games where session_id = pg_temp.sess() and status = 'on_court' and court_no = 2), '[[21,15]]');
select public.fill_court(pg_temp.sess(), 2::smallint);
select public.finish_game((select id from public.games where session_id = pg_temp.sess() and status = 'on_court' and court_no = 1), '[[21,15]]');
select public.fill_court(pg_temp.sess(), 1::smallint);
select public.finish_game((select id from public.games where session_id = pg_temp.sess() and status = 'on_court' and court_no = 2), '[[21,15]]');
select public.fill_court(pg_temp.sess(), 2::smallint);
select public.finish_game((select id from public.games where session_id = pg_temp.sess() and status = 'on_court' and court_no = 1), '[[21,15]]');
select public.fill_court(pg_temp.sess(), 1::smallint);
select public.finish_game((select id from public.games where session_id = pg_temp.sess() and status = 'on_court' and court_no = 2), '[[21,15]]');
select public.fill_court(pg_temp.sess(), 2::smallint);
select public.finish_game((select id from public.games where session_id = pg_temp.sess() and status = 'on_court' and court_no = 1), '[[21,15]]');
select public.fill_court(pg_temp.sess(), 1::smallint);
select public.finish_game((select id from public.games where session_id = pg_temp.sess() and status = 'on_court' and court_no = 2), '[[21,15]]');
select public.fill_court(pg_temp.sess(), 2::smallint);
select public.finish_game((select id from public.games where session_id = pg_temp.sess() and status = 'on_court' and court_no = 1), '[[21,15]]');
select public.fill_court(pg_temp.sess(), 1::smallint);
select public.finish_game((select id from public.games where session_id = pg_temp.sess() and status = 'on_court' and court_no = 2), '[[21,15]]');
select public.fill_court(pg_temp.sess(), 2::smallint);
select public.finish_game(id) from public.games where session_id = pg_temp.sess() and status = 'on_court';
reset role;

-- What happened, per player.
create temporary table sim as
with lineup as (
  select gp.game_id, gp.player_id, gp.side from public.game_players gp
  join public.games g on g.id = gp.game_id
  where g.session_id = (select max(id) from public.sessions) and g.status = 'finished')
select p.name, left(p.name, 1) as tier, p.name = 'B5' as flex,
       (select count(*) from lineup l where l.player_id = p.id) as games,
       (select count(*) from lineup a join lineup b on a.game_id = b.game_id and a.side = b.side
          and a.player_id = p.id and b.player_id <> p.id join public.players q on q.id = b.player_id
         where left(q.name, 1) = 'C') as c_partners,
       (select max(c) from (select count(*) c from lineup a join lineup b on a.game_id = b.game_id
          and a.side = b.side and a.player_id = p.id and b.player_id <> p.id group by b.player_id) x) as max_same_partner
from public.players p where not p.is_guest;

\o
select name, tier, flex, games, c_partners, max_same_partner from sim order by name;
\o /dev/null
select pg_temp.check((select count(*) from public.games where session_id = (select max(id) from public.sessions)
  and status = 'finished') = 26, '26 games played');
select pg_temp.check((select max(games) - min(games) from sim) <= 1, 'everyone within one game of each other');
select pg_temp.check((select abs(avg(c_partners) filter (where tier = 'A' and not flex)
                              - avg(c_partners) filter (where tier = 'B' and not flex)) from sim) <= 1,
  'C partners shared evenly between the A and B groups (within 1 on average)');
select pg_temp.check((select c_partners * 2 <= games + 1 from sim where flex),
  'Flex player has a C partner in at most about half their games');
select pg_temp.check((select max(max_same_partner) from sim) <= 3, 'nobody partners the same person more than 3 times');

\echo 'ALL MATCH-ENGINE TESTS PASSED'
