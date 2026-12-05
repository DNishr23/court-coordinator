-- Court Coordinator: access rules
--
-- Who can do what (business rules BR-01 to BR-07):
--   anon (players)      no table access. They call get_board(join_code), which returns
--                       operational data only: names, courts, queue, scores, fairness.
--   co_organizer        reads the group's operational tables; changes them only through
--                       the functions in the next migration (run courts, Players today).
--   admin               same, plus roster and settings.
--   admin + tier code   skill data, through functions that check a live unlock.
--
-- Nobody writes tables directly: every change goes through a function that also writes
-- the event log, so the state and the log can never disagree.

------------------------------------------------------------------------------
-- Helper functions
------------------------------------------------------------------------------

grant usage on schema private to authenticated;

create function private.member_role(p_group uuid)
returns text
language sql stable security definer set search_path = '' as $$
  select m.role from public.group_members m
  where m.group_id = p_group and m.user_id = auth.uid()
$$;

create function private.is_staff(p_group uuid)
returns boolean
language sql stable security definer set search_path = '' as $$
  select private.member_role(p_group) is not null
$$;

create function private.is_admin(p_group uuid)
returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(private.member_role(p_group) = 'admin', false)
$$;

-- True only while this user has a live tier-code unlock for the group.
create function private.has_skill_access(p_group uuid)
returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1
    from private.skill_unlocks u
    join public.group_members m on m.group_id = u.group_id and m.user_id = u.user_id
    where u.group_id = p_group and u.user_id = auth.uid()
      and u.expires_at > now() and m.can_unlock_skill and m.role = 'admin'
  )
$$;

create function private.group_of_session(p_session bigint)
returns uuid
language sql stable security definer set search_path = '' as $$
  select group_id from public.sessions where id = p_session
$$;

create function private.group_of_game(p_game bigint)
returns uuid
language sql stable security definer set search_path = '' as $$
  select s.group_id from public.games g join public.sessions s on s.id = g.session_id
  where g.id = p_game
$$;

create function private.group_of_player(p_player bigint)
returns uuid
language sql stable security definer set search_path = '' as $$
  select group_id from public.players where id = p_player
$$;

revoke all on all functions in schema private from public;
grant execute on function
  private.member_role(uuid), private.is_staff(uuid), private.is_admin(uuid),
  private.has_skill_access(uuid), private.group_of_session(bigint),
  private.group_of_game(bigint), private.group_of_player(bigint)
to authenticated;

------------------------------------------------------------------------------
-- Table privileges: read-only for staff, nothing for anon
------------------------------------------------------------------------------

revoke all on all tables in schema public from anon, authenticated;
revoke all on all tables in schema private from anon, authenticated;

-- Formats are reference data: anyone may read them.
grant select on public.formats to anon, authenticated;

grant select on
  public.groups, public.group_members, public.group_settings, public.players,
  public.player_balance, public.sessions, public.session_players,
  public.games, public.game_scores, public.game_players
to authenticated;

------------------------------------------------------------------------------
-- Row-level security: staff see only their own groups
------------------------------------------------------------------------------

alter table public.groups           enable row level security;
alter table public.group_members    enable row level security;
alter table public.group_settings   enable row level security;
alter table public.players          enable row level security;
alter table public.player_balance   enable row level security;
alter table public.sessions         enable row level security;
alter table public.session_players  enable row level security;
alter table public.games            enable row level security;
alter table public.game_players     enable row level security;
alter table public.game_scores      enable row level security;
alter table public.formats          enable row level security;

alter table private.player_skill    enable row level security;
alter table private.group_style     enable row level security;
alter table private.session_style   enable row level security;
alter table private.skill_unlocks   enable row level security;
alter table private.event_log       enable row level security;
-- No policies on private tables: with RLS on and no grants, only security-definer
-- functions and the service role (used by the pipeline) can read them.

create policy staff_read on public.groups
  for select to authenticated using (private.is_staff(id));

create policy staff_read on public.group_members
  for select to authenticated using (private.is_staff(group_id));

create policy staff_read on public.group_settings
  for select to authenticated using (private.is_staff(group_id));

create policy staff_read on public.players
  for select to authenticated using (private.is_staff(group_id));

create policy staff_read on public.player_balance
  for select to authenticated using (private.is_staff(private.group_of_player(player_id)));

create policy staff_read on public.sessions
  for select to authenticated using (private.is_staff(group_id));

create policy staff_read on public.session_players
  for select to authenticated using (private.is_staff(private.group_of_session(session_id)));

create policy staff_read on public.games
  for select to authenticated using (private.is_staff(private.group_of_session(session_id)));

create policy staff_read on public.game_players
  for select to authenticated using (private.is_staff(private.group_of_game(game_id)));

create policy staff_read on public.game_scores
  for select to authenticated using (private.is_staff(private.group_of_game(game_id)));

create policy anyone_read on public.formats
  for select to anon, authenticated using (true);
