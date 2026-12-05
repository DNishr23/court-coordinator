-- Demo data for the player board: starts a practice session with one finished game
-- and one game on court. Change the email to yours, then Run.
do $$
declare
  v_me      uuid := (select id from auth.users where email = 'YOUR-EMAIL-HERE');
  v_group   uuid;
  v_session bigint;
  v_game    bigint;
  p         bigint[];
begin
  if v_me is null then raise exception 'Put your owner email in the first line'; end if;
  -- Act as you for this run only, so the functions' role checks pass.
  perform set_config('request.jwt.claim.sub', v_me::text, true);

  select group_id into v_group from public.group_members where user_id = v_me limit 1;
  select array_agg(id order by name) into p from public.players where group_id = v_group and active and not is_guest;
  if cardinality(p) < 6 then raise exception 'Add at least 6 active players first'; end if;

  v_session := public.start_session(v_group);

  v_game := public.start_game(v_session, 1::smallint, array[p[1], p[2]], array[p[3], p[4]]);
  perform public.finish_game(v_game, '[[21,17]]');

  perform public.start_game(v_session, 1::smallint, array[p[5], p[6]], array[p[1], p[3]]);
end $$;
