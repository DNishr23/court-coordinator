-- Ends the demo session: cancels any game still on court, then ends the session.
-- Change the email to yours, then Run.
do $$
declare
  v_me    uuid := (select id from auth.users where email = 'YOUR-EMAIL-HERE');
  v_group uuid;
  v_game  bigint;
begin
  if v_me is null then raise exception 'Put your owner email in the first line'; end if;
  perform set_config('request.jwt.claim.sub', v_me::text, true);
  select group_id into v_group from public.group_members where user_id = v_me limit 1;
  for v_game in
    select g.id from public.games g join public.sessions s on s.id = g.session_id
     where s.group_id = v_group and s.status = 'live' and g.status = 'on_court'
  loop
    perform public.void_game(v_game);
  end loop;
  perform public.end_session(s.id) from public.sessions s where s.group_id = v_group and s.status = 'live';
end $$;
