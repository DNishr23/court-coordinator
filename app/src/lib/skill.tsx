// Skill data (tiers, Flex, match style) for the organizer's private screens.
//
// Rules this follows (BR-01 to BR-05):
//  - Nothing here loads unless the database says this person may use the tier code AND
//    they have unlocked it with the code. The database enforces both; this file only asks.
//  - Opening the app relocks: an unlock left from an earlier visit is cleared on load.
//  - The unlock expires on the server; the screen locks itself at the same moment.
//  - Never pass anything from here to the players' board.
import { useCallback, useEffect, useState, type ReactNode } from 'react'
import { supabase } from './supabase'
import { SkillContext, type Mode, type SkillState, type Tier } from './useSkill'

type Status = { can_unlock: boolean; code_set?: boolean; unlocked_until?: string | null }

export function SkillProvider({ groupId, children }: { groupId: string; children: ReactNode }) {
  const [status, setStatus] = useState<Status>({ can_unlock: false })
  const [tiers, setTiers] = useState<Record<number, Tier>>({})
  const [flex, setFlex] = useState<Record<number, boolean>>({})
  const [mode, setModeState] = useState<Mode | null>(null)
  const unlocked = !!status.unlocked_until

  const readStatus = useCallback(async () => {
    const { data } = await supabase.rpc('skill_status', { p_group: groupId })
    setStatus((data as Status) ?? { can_unlock: false })
    return (data as Status) ?? { can_unlock: false }
  }, [groupId])

  const clearSkill = () => {
    setTiers({})
    setFlex({})
    setModeState(null)
  }

  // On open: relock anything left unlocked, then read the status (BR-03).
  useEffect(() => {
    let current = true
    supabase.rpc('lock_skill', { p_group: groupId }).then(async () => {
      const { data } = await supabase.rpc('skill_status', { p_group: groupId })
      if (current) setStatus((data as Status) ?? { can_unlock: false })
    })
    return () => {
      current = false
    }
  }, [groupId])

  // While unlocked: read tiers, Flex and match style; lock again when the unlock expires.
  useEffect(() => {
    if (!status.unlocked_until) return
    let current = true
    Promise.all([
      supabase.rpc('get_skill', { p_group: groupId }),
      supabase.rpc('get_match_style', { p_group: groupId }),
    ]).then(([skill, style]) => {
      if (!current) return
      const t: Record<number, Tier> = {}
      const f: Record<number, boolean> = {}
      for (const row of (skill.data ?? []) as { player_id: number; tier: Tier; flex: boolean }[]) {
        t[row.player_id] = row.tier
        f[row.player_id] = row.flex
      }
      setTiers(t)
      setFlex(f)
      setModeState((style.data as Mode) ?? 'bal')
    })
    const ms = new Date(status.unlocked_until).getTime() - Date.now()
    const timer = setTimeout(() => {
      clearSkill()
      setStatus((s) => ({ ...s, unlocked_until: null }))
    }, Math.max(0, ms))
    return () => {
      current = false
      clearTimeout(timer)
    }
  }, [groupId, status.unlocked_until])

  const value: SkillState = {
    canUnlock: status.can_unlock,
    codeSet: !!status.code_set,
    unlocked,
    tiers,
    flex,
    mode,
    async unlock(code) {
      const { data } = await supabase.rpc('unlock_skill', { p_group: groupId, p_code: code })
      if (data === true) await readStatus()
      return data === true
    },
    async lock() {
      await supabase.rpc('lock_skill', { p_group: groupId })
      clearSkill()
      await readStatus()
    },
    async setCode(code, current) {
      const { error } = await supabase.rpc('set_tier_code', { p_group: groupId, p_new_code: code, p_current_code: current ?? null })
      if (error) return error.message
      await readStatus()
      return null
    },
    async setSkill(playerId, tier, isFlex) {
      const { error } = await supabase.rpc('set_player_skill', { p_player: playerId, p_tier: tier, p_flex: isFlex })
      if (error) return error.message
      setTiers((t) => ({ ...t, [playerId]: tier }))
      setFlex((f) => ({ ...f, [playerId]: isFlex }))
      return null
    },
    async setMode(next) {
      const { error } = await supabase.rpc('set_match_style', { p_group: groupId, p_mode: next })
      if (error) return error.message
      setModeState(next)
      return null
    },
  }

  return <SkillContext.Provider value={value}>{children}</SkillContext.Provider>
}
