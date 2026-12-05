-- Undo, swap, people who run the group, and archiving.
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
create or replace function pg_temp.on_court(p_court int) returns bigint
language sql as $$ select id from public.games where session_id = pg_temp.sess() and court_no = p_court and status = 'on_court' $$;
create or replace function pg_temp.pid(p_name text) returns bigint
language sql as $$ select id from public.players where name = p_name $$;
create or replace function pg_temp.games_of(p_name text) returns int
language sql as $$ select games_played from public.session_players where session_id = pg_temp.sess() and player_id = pg_temp.pid(p_name) $$;
create or replace function pg_temp.lineup(p_game bigint) returns text
language sql as $$ select string_agg(p.name, ',' order by p.name) from public.game_players gp
  join public.players p on p.id = gp.player_id where gp.game_id = p_game and gp.left_at is null $$;
grant execute on all functions in schema pg_temp to anon, authenticated;
set client_min_messages = notice;

insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-000000000001', 'owner@test.local'),
  ('00000000-0000-0000-0000-000000000002', 'coorg@test.local'),
  ('00000000-0000-0000-0000-000000000003', 'friend@test.local');

select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000001', false);
set role authenticated;
insert into t values ('g', public.create_group('Undo Test', 'undo-test'));
select public.set_member((select v::uuid from t where k = 'g'), 'coorg@test.local', 'co_organizer');
select public.add_player((select v::uuid from t where k = 'g'), n)
  from unnest(array['Ann','Ben','Cal','Dee','Eve','Fay','Gus','Hal','Ivy','Jon']) n;
reset role;

\echo '--- Undo the latest Game finished'
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
set role authenticated;
select public.start_session((select v::uuid from t where k = 'g'));
select public.fill_open_courts(pg_temp.sess());
insert into t select 'g1', pg_temp.on_court(1);
insert into t select 'g1players', pg_temp.lineup(pg_temp.on_court(1));
select public.finish_game((select v::bigint from t where k = 'g1'), '[[21,12]]');
insert into t select 'refill', pg_temp.on_court(1);
select pg_temp.check((select v from t where k = 'refill') is not null, 'Game finished refilled court 1');
select public.undo_finish((select v::bigint from t where k = 'g1'));
select pg_temp.check(pg_temp.on_court(1) = (select v::bigint from t where k = 'g1'), 'the game is back on court 1');
select pg_temp.check((select status from public.games where id = (select v::bigint from t where k = 'refill')) = 'void',
  'the automatic refill is cancelled');
select pg_temp.check((select sum(games_played) from public.session_players where session_id = pg_temp.sess()) = 0,
  'nobody keeps a game: all counts back to zero');
select pg_temp.check(not exists (select 1 from public.game_scores where game_id = (select v::bigint from t where k = 'g1')),
  'the score is removed');
select pg_temp.check(pg_temp.lineup((select v::bigint from t where k = 'g1')) = (select v from t where k = 'g1players'),
  'the same four are on court');

select public.finish_game((select v::bigint from t where k = 'g1'));
select public.finish_game(pg_temp.on_court(2));
select pg_temp.check(pg_temp.error_of($$select public.undo_finish((select v::bigint from t where k='g1'))$$)
  like 'Only the latest%', 'only the latest finished game can be undone');
reset role;
update public.games set ended_at = now() - interval '20 minutes', started_at = now() - interval '28 minutes'
 where session_id = pg_temp.sess() and status = 'finished';
set role authenticated;
select pg_temp.check(pg_temp.error_of($$select public.undo_finish((select id from public.games where session_id = pg_temp.sess()
  and status = 'finished' order by ended_at desc, id desc limit 1))$$) like 'Too late%', 'undo stops after 15 minutes');

\echo '--- Swap a player mid-game'
select public.set_auto_fill(pg_temp.sess(), false);
select public.void_game(id) from public.games where session_id = pg_temp.sess() and status = 'on_court';
insert into t select 's1', public.fill_court(pg_temp.sess(), 1::smallint);
insert into t select 'off', (select p.name from public.game_players gp join public.players p on p.id = gp.player_id
  where gp.game_id = (select v::bigint from t where k = 's1') order by p.name limit 1);
insert into t select 'offgames', pg_temp.games_of((select v from t where k = 'off'))::text;
insert into t select 'inid', public.swap_player((select v::bigint from t where k = 's1'), pg_temp.pid((select v from t where k = 'off')));
insert into t select 'in', name from public.players where id = (select v::bigint from t where k = 'inid');
select pg_temp.check(pg_temp.lineup((select v::bigint from t where k = 's1')) like '%' || (select v from t where k = 'in') || '%'
  and pg_temp.lineup((select v::bigint from t where k = 's1')) not like '%' || (select v from t where k = 'off') || '%',
  'the next in line takes the place');
select pg_temp.check((select status from public.session_players where session_id = pg_temp.sess()
  and player_id = pg_temp.pid((select v from t where k = 'off'))) = 'out', 'the player coming off leaves for today');
insert into t select 'ingames', pg_temp.games_of((select v from t where k = 'in'))::text;
select public.finish_game((select v::bigint from t where k = 's1'));
select pg_temp.check(pg_temp.games_of((select v from t where k = 'off'))::text = (select v from t where k = 'offgames'),
  'no credit for the partial game');
select pg_temp.check(pg_temp.games_of((select v from t where k = 'in')) = (select v::int + 1 from t where k = 'ingames'),
  'the game counts for the player who finished it');

insert into t select 's2', public.fill_court(pg_temp.sess(), 1::smallint);
insert into t select 'off2', (select p.name from public.game_players gp join public.players p on p.id = gp.player_id
  where gp.game_id = (select v::bigint from t where k = 's2') order by p.name limit 1);
select public.swap_player((select v::bigint from t where k = 's2'), pg_temp.pid((select v from t where k = 'off2')), null, 'rest1');
select pg_temp.check((select status from public.session_players where session_id = pg_temp.sess()
  and player_id = pg_temp.pid((select v from t where k = 'off2'))) = 'rest1', 'or sits out the next game');
-- Swapping the same player back in reuses their place.
select public.set_player_status(pg_temp.sess(), pg_temp.pid((select v from t where k = 'off2')), 'play');
select public.swap_player((select v::bigint from t where k = 's2'),
  (select gp.player_id from public.game_players gp where gp.game_id = (select v::bigint from t where k = 's2')
     and gp.left_at is null and gp.joined_at > (select started_at from public.games where id = (select v::bigint from t where k = 's2'))
   limit 1),
  pg_temp.pid((select v from t where k = 'off2')));
select pg_temp.check(pg_temp.lineup((select v::bigint from t where k = 's2')) like '%' || (select v from t where k = 'off2') || '%'
  and (select count(*) from public.game_players where game_id = (select v::bigint from t where k = 's2') and left_at is null) = 4,
  'a swap can be reversed by swapping back');
reset role;
set role anon;
select pg_temp.check(pg_temp.fails($$select public.swap_player(1, 1)$$), 'players cannot swap');
reset role;

\echo '--- People who run the group'
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
set role authenticated;
select pg_temp.check((select count(*) from public.list_members((select v::uuid from t where k = 'g'))) = 2,
  'co-organizer can see who runs the group');
select pg_temp.check(pg_temp.fails($$select public.set_member((select v::uuid from t where k='g'), 'friend@test.local', 'co_organizer')$$),
  'co-organizer cannot add people');
reset role;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000001', false);
set role authenticated;
select public.set_member((select v::uuid from t where k = 'g'), 'friend@test.local', 'co_organizer');
select pg_temp.check((select string_agg(email || ':' || role || ':' || is_owner, ' ' order by email)
  from public.list_members((select v::uuid from t where k = 'g')))
  = 'coorg@test.local:co_organizer:false friend@test.local:co_organizer:false owner@test.local:admin:true',
  'owner adds a co-organizer by email');
select public.set_member((select v::uuid from t where k = 'g'), 'friend@test.local', null);
select pg_temp.check((select count(*) from public.list_members((select v::uuid from t where k = 'g'))) = 2, 'and removes them');
select pg_temp.check(pg_temp.error_of($$select public.set_member((select v::uuid from t where k='g'), 'nobody@test.local', 'co_organizer')$$)
  like 'No account%', 'an unknown email says to add the account first');
select pg_temp.check(pg_temp.fails($$select public.set_member((select v::uuid from t where k='g'), 'owner@test.local', null)$$),
  'the owner cannot remove themselves');

\echo '--- Rename a player and archive a group'
select public.update_player(pg_temp.pid('Ann'), 'Anne', null);
select pg_temp.check(exists (select 1 from public.players where name = 'Anne'), 'organizer renames a player');
select pg_temp.check(pg_temp.error_of($$select public.set_group_archived((select v::uuid from t where k='g'), true)$$)
  = 'End the session first.', 'a group with a live session cannot be archived');
select public.void_game(id) from public.games where session_id = pg_temp.sess() and status = 'on_court';
select public.end_session(pg_temp.sess());
select public.set_group_archived((select v::uuid from t where k = 'g'), true);
select pg_temp.check((select archived_at is not null from public.groups), 'owner archives the group');
select public.set_group_archived((select v::uuid from t where k = 'g'), false);
select pg_temp.check((select archived_at is null from public.groups), 'and brings it back');
reset role;

\echo 'ALL UNDO-SWAP-PEOPLE TESTS PASSED'
