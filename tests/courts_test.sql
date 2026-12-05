-- Court times: courts opening later, closing after a game or straight away, being added,
-- renamed and too close to closing to refill; automatic refill; what the board shows.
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
create temporary table t (k text primary key, v text);
grant all on t to anon, authenticated;
create or replace function pg_temp.sess() returns bigint
language sql as $$ select id from public.sessions where status = 'live' $$;
create or replace function pg_temp.on_court(p_court int) returns bigint
language sql as $$ select id from public.games where session_id = pg_temp.sess() and court_no = p_court and status = 'on_court' $$;
create or replace function pg_temp.court(p_court int) returns public.session_courts
language sql as $$ select * from public.session_courts where session_id = pg_temp.sess() and court_no = p_court $$;
grant execute on all functions in schema pg_temp to anon, authenticated;
set client_min_messages = notice;

insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-000000000001', 'owner@test.local'),
  ('00000000-0000-0000-0000-000000000002', 'coorg@test.local');

select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000001', false);
set role authenticated;
insert into t values ('g', public.create_group('Court Test', 'court-test'));
select public.set_member((select v::uuid from t where k = 'g'), 'coorg@test.local', 'co_organizer');
select public.add_player((select v::uuid from t where k = 'g'), n)
  from unnest(array['Ann','Ben','Cal','Dee','Eve','Fay','Gus','Hal','Ivy','Jon','Kim','Lee']) n;
reset role;

\echo '--- A court that opens later'
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
set role authenticated;
select public.start_session((select v::uuid from t where k = 'g'), now() + interval '2 hours',
  jsonb_build_array(
    jsonb_build_object('opens_at', now() - interval '1 minute', 'closes_at', now() + interval '2 hours'),
    jsonb_build_object('opens_at', now() + interval '30 minutes', 'closes_at', now() + interval '90 minutes')));
select public.fill_open_courts(pg_temp.sess());
select pg_temp.check(pg_temp.on_court(1) is not null and pg_temp.on_court(2) is null,
  'only the open court is filled');
select pg_temp.check(pg_temp.fails($$select public.fill_court(pg_temp.sess(), 2::smallint)$$),
  'a court cannot be filled before it opens');
reset role;
insert into t select 'code', join_code from public.groups;
set role anon;
insert into t select 'b1', public.get_board((select v from t where k = 'code'))::text;
reset role;
select pg_temp.check(jsonb_array_length((select v::jsonb -> 'courts' from t where k = 'b1')) = 2
  and (select (v::jsonb -> 'courts' -> 1 ->> 'opens_at')::timestamptz > now() from t where k = 'b1')
  and (select v::jsonb -> 'courts' -> 1 -> 'sides' from t where k = 'b1') = 'null'::jsonb,
  'the board shows court 2 with its opening time and nobody on it');

\echo '--- Moving a court''s time fills it'
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
set role authenticated;
select public.set_court(pg_temp.sess(), 2::smallint, now() - interval '1 minute', now() + interval '90 minutes', null);
select pg_temp.check(pg_temp.on_court(2) is not null, 'opening court 2 now fills it automatically');

\echo '--- Close after this game'
select public.close_court(pg_temp.sess(), 2::smallint, 'after_game');
select pg_temp.check((pg_temp.court(2)).closing_after_game and pg_temp.on_court(2) is not null,
  'the game on court 2 carries on');
insert into t select 'c2game', pg_temp.on_court(2);
select public.finish_game((select v::bigint from t where k = 'c2game'), '[[21,18]]');
select pg_temp.check((pg_temp.court(2)).closes_at <= now() and pg_temp.on_court(2) is null,
  'when it finishes, court 2 closes and is not refilled');
select pg_temp.check((select count(*) from public.session_players sp join public.game_players gp
    on gp.player_id = sp.player_id and gp.game_id = (select v::bigint from t where k = 'c2game')
  where sp.session_id = pg_temp.sess() and sp.games_played = 1) = 4,
  'that last game counted for its four players');

\echo '--- Close now'
insert into t select 'c1game', pg_temp.on_court(1);
insert into t select 'before', (select sum(games_played) from public.session_players where session_id = pg_temp.sess())::text;
select public.close_court(pg_temp.sess(), 1::smallint, 'now');
select pg_temp.check((select status from public.games where id = (select v::bigint from t where k = 'c1game')) = 'void',
  'closing now cancels the game on it');
select pg_temp.check((select sum(games_played) from public.session_players where session_id = pg_temp.sess())::text
  = (select v from t where k = 'before'), 'nobody is credited with the cancelled game');
select pg_temp.check((select count(*) from public.session_players sp join public.game_players gp
    on gp.player_id = sp.player_id and gp.game_id = (select v::bigint from t where k = 'c1game')
  where sp.session_id = pg_temp.sess() and sp.waiting_since is not null) = 4,
  'its four players are back in the queue');

\echo '--- Adding and naming a court'
insert into t select 'c3', public.add_court(pg_temp.sess(), null, now() + interval '1 hour', 'Court 5');
select pg_temp.check((select v from t where k = 'c3') = '3' and pg_temp.on_court(3) is not null,
  'an added court opens now and fills automatically');
reset role;
set role anon;
insert into t select 'b2', public.get_board((select v from t where k = 'code'))::text;
reset role;
select pg_temp.check((select v::jsonb -> 'courts' -> 0 ->> 'label' from t where k = 'b2') = 'Court 5'
  and jsonb_array_length((select v::jsonb -> 'courts' from t where k = 'b2')) = 1,
  'the board shows the new label and drops the closed courts');
select pg_temp.check((select v !~* '"(tier|flex|mode|style|rating|strength|skill)"|"comp"|"bal"' from t where k = 'b2'),
  'the board still carries no skill information');

\echo '--- Too little time left'
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
set role authenticated;
select public.set_court(pg_temp.sess(), 3::smallint, null, now() + interval '3 minutes', 'Court 5');
select public.finish_game(pg_temp.on_court(3));
select pg_temp.check(pg_temp.on_court(3) is null,
  'a court closing before a game could finish is not refilled');

\echo '--- Refill by hand'
select public.set_court(pg_temp.sess(), 3::smallint, null, now() + interval '1 hour', 'Court 5');
select pg_temp.check(pg_temp.on_court(3) is not null, 'extending the court refills it');
select public.set_auto_fill(pg_temp.sess(), false);
select public.finish_game(pg_temp.on_court(3));
select pg_temp.check(pg_temp.on_court(3) is null, 'with automatic refill off, Game finished leaves the court empty');
reset role;
select pg_temp.check((select count(*) from private.event_log where event_type = 'court_changed') = 6,
  'every court change is logged');

\echo '--- Who may change courts'
set role anon;
select pg_temp.check(pg_temp.fails($$select public.add_court(1)$$), 'players cannot add courts');
select pg_temp.check(pg_temp.fails($$select public.close_court(1, 1::smallint, 'now')$$), 'players cannot close courts');
reset role;

\echo 'ALL COURT-TIME TESTS PASSED'
