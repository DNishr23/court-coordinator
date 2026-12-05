// Shapes of the rows the app reads. They mirror the database tables in supabase/migrations.

export type Role = 'admin' | 'co_organizer'

export type Format = {
  code: string
  name: string
  players_per_side: number
  venue_word: string
}

export type Group = {
  id: string
  name: string
  slug: string
  join_code: string
  format_code: string
  owner_id: string
  archived_at: string | null
}

// One row per group the signed-in person helps run.
export type Membership = {
  role: Role
  can_unlock_skill: boolean
  group: Group
}

export type Player = {
  id: number
  name: string
  active: boolean
  is_guest: boolean
}

// What staff see as their role. Kept neutral: no "Admin" label on screen (BR-05).
export const roleLabel: Record<Role, string> = {
  admin: 'Organizer',
  co_organizer: 'Co-organizer',
}
