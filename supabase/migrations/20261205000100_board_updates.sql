-- Instant updates for the board and staff screens.
--
-- Every change already goes through private.log_event. It now also sends a small
-- "changed" message on the group's realtime channel (board:<join_code>), and open
-- screens re-read the board when they hear it. The message carries no data, so it
-- reveals nothing; the board itself still comes from get_board.

create function private.notify_board(p_group uuid)
returns void
language plpgsql security definer set search_path = '' as $$
declare v_code text;
begin
  select join_code into v_code from public.groups where id = p_group;
  if v_code is null then
    return;
  end if;
  begin
    -- Called dynamically so the migration also runs where Realtime doesn't exist (local tests).
    execute 'select realtime.send($1, $2, $3, $4)'
      using jsonb_build_object('at', now()), 'changed', 'board:' || v_code, false;
  exception when others then
    null;  -- no Realtime: screens still refresh on their timer
  end;
end $$;

create or replace function private.log_event(
  p_group uuid, p_session bigint, p_type text, p_payload jsonb default '{}'::jsonb)
returns void
language plpgsql security definer set search_path = '' as $$
begin
  insert into private.event_log (group_id, session_id, event_type, actor_id, payload)
  values (p_group, p_session, p_type, auth.uid(), coalesce(p_payload, '{}'::jsonb));
  perform private.notify_board(p_group);
end $$;

revoke all on function private.notify_board(uuid), private.log_event(uuid, bigint, text, jsonb)
  from public, anon, authenticated;
