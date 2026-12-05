// Shared shape and hook for skill data; the provider lives in skill.tsx.
import { createContext, useContext } from 'react'

export type Tier = 'A' | 'B' | 'C'
export type Mode = 'bal' | 'comp'

export type SkillState = {
  canUnlock: boolean
  codeSet: boolean
  unlocked: boolean
  tiers: Record<number, Tier>
  flex: Record<number, boolean>
  mode: Mode | null
  unlock: (code: string) => Promise<boolean>
  lock: () => Promise<void>
  setCode: (code: string, current?: string) => Promise<string | null>
  setSkill: (playerId: number, tier: Tier, flex: boolean) => Promise<string | null>
  setMode: (mode: Mode) => Promise<string | null>
}

export const SkillContext = createContext<SkillState | null>(null)

export function useSkill() {
  const value = useContext(SkillContext)
  if (!value) throw new Error('useSkill must be used inside SkillProvider')
  return value
}

