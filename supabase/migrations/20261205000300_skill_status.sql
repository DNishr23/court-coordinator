-- Tier-code status for the app's private screens.
--
-- Tells the app whether this person may use the tier code, whether a code has been set,
-- and until when the current unlock lasts. It never returns tiers, Flex or match style:
-- those still need get_skill / get_match_style while unlocked (BR-02, BR-03).

create function public.skill_status(p_group uuid)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_allowed boolean;
begin
  select coalesce(bool_or(m.can_unlock_skill and m.role = 'admin'), false) into v_allowed
    from public.group_members m
   where m.group_id = p_group and m.user_id = auth.uid();
  if not v_allowed then
    return jsonb_build_object('can_unlock', false);
  end if;
  return jsonb_build_object(
    'can_unlock', true,
    'code_set', (select tier_code_hash is not null from private.group_style where group_id = p_group),
    'unlocked_until', (select expires_at from private.skill_unlocks
                        where group_id = p_group and user_id = auth.uid() and expires_at > now()));
end $$;

revoke all on function public.skill_status(uuid) from public, anon;
grant execute on function public.skill_status(uuid) to authenticated;
