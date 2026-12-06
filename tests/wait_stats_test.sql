-- Step 11: waiting for the other court, stats (public and tier-code only), exports.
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
grant execute on all functions in schema pg_temp to anon, authenticated;
set client_min_messages = notice;

insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-000000000001', 'owner@test.local'),
  ('00000000-0000-0000-0000-000000000002', 'coorg@test.local');

select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000001', false);
set role authenticated;
insert into t values ('g', public.create_group('Wait Test', 'wait-test'));
select public.set_member((select v::uuid from t where k = 'g'), 'coorg@test.local', 'co_organizer');
select public.add_player((select v::uuid from t where k = 'g'), n)
  from unnest(array['Ann','Ben','Cal','Dee','Eve','Fay','Gus','Hal','Ivy','Jon','Kim','Lee']) n;
select public.set_tier_code((select v::uuid from t where k = 'g'), 'tier-code-123');
reset role;
insert into t select 'code', join_code from public.groups;

\echo '--- Default: refill straight away'
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
set role authenticated;
select public.start_session((select v::uuid from t where k = 'g'), now() + interval '2 hours',
  jsonb_build_array(
    jsonb_build_object('opens_at', now() - interval '1 minute', 'closes_at', now() + interval '2 hours'),
    jsonb_build_object('opens_at', now() - interval '1 minute', 'closes_at', now() + interval '2 hours')));
select public.fill_open_courts(pg_temp.sess());
select pg_temp.check(pg_temp.on_court(1) is not null and pg_temp.on_court(2) is not null,
  'both courts fill at the start');
select public.finish_game(pg_temp.on_court(1), '[[21,15]]');
select pg_temp.check(pg_temp.on_court(1) is not null, 'with no wait set, court 1 refills straight away');

\echo '--- Wait 10 minutes'
select public.set_wait(pg_temp.sess(), 10::smallint);
select pg_temp.check((select wait_minutes from public.sessions where id = pg_temp.sess()) = 10, 'the wait is saved');
select pg_temp.check(pg_temp.fails($$select public.set_wait(pg_temp.sess(), 7::smallint)$$), 'only 0, 5, 10 or 15 minutes');
select public.finish_game(pg_temp.on_court(1), '[[21,17]]');
select pg_temp.check(pg_temp.on_court(1) is null, 'court 1 waits while court 2 is still playing');
select pg_temp.check((select count(*) from public.court_waits(pg_temp.sess())) = 1
  and (select wait_until > now() + interval '9 minutes' from public.court_waits(pg_temp.sess())),
  'staff see court 1 waiting for about 10 minutes');
select public.fill_open_courts(pg_temp.sess());
select pg_temp.check(pg_temp.on_court(1) is null, 'asking for a fill early still waits');
reset role;
set role anon;
insert into t select 'b1', public.get_board((select v from t where k = 'code'))::text;
reset role;
select pg_temp.check((select (v::jsonb -> 'courts' -> 0 ->> 'waiting_until') is not null
    and (v::jsonb -> 'courts' -> 1 -> 'waiting_until') = 'null'::jsonb
    and (v::jsonb -> 'session' ->> 'wait_minutes') = '10' from t where k = 'b1'),
  'the board shows court 1 waiting and court 2 playing');

\echo '--- Both refill together when the other court finishes'
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
set role authenticated;
select public.finish_game(pg_temp.on_court(2), '[[19,21]]');
select pg_temp.check(pg_temp.on_court(1) is not null and pg_temp.on_court(2) is not null,
  'when court 2 finishes, both courts fill together');

\echo '--- The wait runs out'
select public.finish_game(pg_temp.on_court(1), '[[21,10]]');
select pg_temp.check(pg_temp.on_court(1) is null, 'court 1 waits again');
reset role;
-- Pretend 11 minutes have passed since court 1's games finished.
update public.games set started_at = started_at - interval '11 minutes', ended_at = ended_at - interval '11 minutes'
 where session_id = pg_temp.sess() and court_no = 1 and status = 'finished';
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
set role authenticated;
select public.fill_open_courts(pg_temp.sess());
select pg_temp.check(pg_temp.on_court(1) is not null, 'after 10 minutes court 1 fills without court 2');

\echo '--- No waiting for a court that is closing'
select public.close_court(pg_temp.sess(), 2::smallint, 'after_game');
select public.finish_game(pg_temp.on_court(1), '[[21,12]]');
select pg_temp.check(pg_temp.on_court(1) is not null, 'court 1 does not wait for a court closing after its game');
select public.set_court(pg_temp.sess(), 2::smallint, null, now() + interval '2 hours', null);

\echo '--- Fill now never waits'
select public.finish_game(pg_temp.on_court(1), '[[21,14]]');
select pg_temp.check(pg_temp.on_court(1) is null, 'court 1 waits');
select public.fill_court(pg_temp.sess(), 1::smallint);
select pg_temp.check(pg_temp.on_court(1) is not null, 'Fill now fills it anyway');

\echo '--- Wait off fills waiting courts'
select public.finish_game(pg_temp.on_court(1), '[[21,19]]');
select public.set_wait(pg_temp.sess(), 0::smallint);
select pg_temp.check(pg_temp.on_court(1) is not null, 'turning the wait off fills the waiting court');
select public.void_game(pg_temp.on_court(1));
select public.void_game(pg_temp.on_court(2));
select public.end_session(pg_temp.sess());
reset role;

\echo '--- Stats anyone can see'
set role anon;
insert into t select 's1', public.get_stats((select v from t where k = 'code'))::text;
reset role;
select pg_temp.check((select (v::jsonb ->> 'sessions')::int = 1 and (v::jsonb ->> 'games')::int = 7
    and jsonb_array_length(v::jsonb -> 'players') = 12 from t where k = 's1'),
  'stats count the ended session, its 7 finished games and 12 players');
select pg_temp.check((select (select sum((p ->> 'games')::int) from jsonb_array_elements(v::jsonb -> 'players') p) = 28 from t where k = 's1'),
  'games per player add up to 4 per game');
select pg_temp.check((select v !~* '"(tier|flex|mode|style|rating|strength|skill|wins?|loss(es)?|win_pct)"|"comp"|"bal"' from t where k = 's1'),
  'public stats carry no skill information or win/loss');
set role anon;
select pg_temp.check(public.get_stats('no-such-code') is null, 'a wrong link shows nothing');
select pg_temp.check(pg_temp.fails($$select public.get_skill_stats((select v::uuid from t where k = 'g'))$$),
  'players cannot read win/loss');
select pg_temp.check(pg_temp.fails($$select * from public.export_games((select v::uuid from t where k = 'g'))$$),
  'players cannot export');
reset role;

\echo '--- Win/loss and exports'
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
set role authenticated;
select pg_temp.check(pg_temp.fails($$select * from public.export_games((select v::uuid from t where k = 'g'))$$),
  'co-organizers cannot export (BR-02)');
select pg_temp.check(pg_temp.fails($$select public.get_skill_stats((select v::uuid from t where k = 'g'))$$),
  'co-organizers cannot read win/loss');
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000001', false);
select pg_temp.check((select count(*) from public.export_games((select v::uuid from t where k = 'g'))) = 7
  and (select count(*) from public.export_games((select v::uuid from t where k = 'g')) where score is not null) = 7,
  'the organizer exports 7 games with scores');
select pg_temp.check((select count(*) from public.export_attendance((select v::uuid from t where k = 'g'))) = 12,
  'attendance export has 12 rows');
select pg_temp.check(pg_temp.fails($$select public.get_skill_stats((select v::uuid from t where k = 'g'))$$),
  'the organizer needs the tier code for win/loss (BR-02)');
select public.unlock_skill((select v::uuid from t where k = 'g'), 'tier-code-123');
insert into t select 'sk', public.get_skill_stats((select v::uuid from t where k = 'g'))::text;
select pg_temp.check((select (select sum((p ->> 'wins')::int) from jsonb_array_elements(v::jsonb -> 'players') p) = 14
    and (select sum((p ->> 'losses')::int) from jsonb_array_elements(v::jsonb -> 'players') p) = 14 from t where k = 'sk'),
  'with the tier code: 7 scored games give 14 wins and 14 losses');
select pg_temp.check((select jsonb_array_length(v::jsonb -> 'session_styles') = 1 from t where k = 'sk'),
  'with the tier code: match style per session');
select public.lock_skill((select v::uuid from t where k = 'g'));
select pg_temp.check(pg_temp.fails($$select public.get_skill_stats((select v::uuid from t where k = 'g'))$$),
  'locking hides win/loss again');
reset role;

\echo 'ALL WAIT AND STATS TESTS PASSED'
