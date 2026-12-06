// What get_board returns: operational information only (BR-01, BR-06). Shared by the
// players' board, Copy to chat and the 3D view. Never add skill information here.

export type BoardCourt = {
  court: number
  label: string | null
  opens_at: string
  closes_at: string | null
  closing: boolean
  waiting_until: string | null // free court holding for the other court, until this time
  started_at: string | null
  sides: string[][] | null
}

export type BoardData = {
  group: { name: string }
  format: { name: string; sport: string; venue_word: string; players_per_side: number }
  session: { live: boolean; started_at: string; planned_end_at: string | null; court_count: number; wait_minutes: number } | null
  courts: BoardCourt[]
  next_up: string[]
  resting: { name: string; status: 'rest1' | 'rest2' | 'break' }[]
  leaving: { name: string; leaves_at: string }[]
  recent_results: { ended_at: string; sets: [number, number][] | null; sides: string[][] }[]
  fairness: { name: string; games: number; waited_min: number; partners: number; carry: number }[]
  plan: {
    current_round: number | null
    total_rounds: number | null
    next: { round: number; start: string; games: { court: number; label: string | null; sides: string[][] }[]; sitting: string[] | null }[]
  } | null
}

export const capital = (word: string) => word.charAt(0).toUpperCase() + word.slice(1)
export const sideText = (names: string[] | null) => (names ?? []).join(' & ')
export const courtName = (c: { court: number; label: string | null }, venue: string) => c.label || `${capital(venue)} ${c.court}`
