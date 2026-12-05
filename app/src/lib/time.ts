// Small time helpers shared by the session screens. Times are shown and typed in the
// phone's local time; the database stores full timestamps.

export const clock = (iso: string) => new Date(iso).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })

// "HH:MM" for a time input, from a timestamp.
export const hhmm = (iso: string | null) => (iso ? new Date(iso).toTimeString().slice(0, 5) : '')

// "21:30" -> timestamp today. If `after` is given and the time would be before it, it means
// the next day (a session running past midnight).
export function atTime(value: string, after?: Date) {
  const [h, m] = value.split(':').map(Number)
  const d = new Date(after ?? Date.now())
  d.setHours(h, m, 0, 0)
  if (after && d < after) d.setDate(d.getDate() + 1)
  return d.toISOString()
}

// "Opens in 12 min" style countdowns.
export const minutesUntil = (iso: string, now: number) => Math.max(0, Math.ceil((new Date(iso).getTime() - now) / 60000))
export const minutesSince = (iso: string, now: number) => Math.max(0, Math.floor((now - new Date(iso).getTime()) / 60000))

// Now, rounded down to the quarter hour, as "HH:MM": a sensible default start time.
export function quarterNow() {
  const d = new Date()
  d.setMinutes(Math.floor(d.getMinutes() / 15) * 15, 0, 0)
  return d.toTimeString().slice(0, 5)
}
