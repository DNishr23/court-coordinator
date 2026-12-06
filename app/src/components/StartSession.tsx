// Start a session: session time, each court's own times, and automatic refill.
// Courts can run for part of the session, e.g. 1 court 9:00-9:30, 2 courts 9:30-10:30,
// then 1 court again until 11:00.
import { useEffect, useState } from 'react'
import { supabase } from '../lib/supabase'
import type { Group } from '../lib/types'
import { atTime, quarterNow } from '../lib/time'

// custom: the court's times were changed by hand, so they no longer follow the session time.
type CourtPlan = { from: string; to: string; label: string; custom: boolean }

const toMin = (t: string) => Number(t.slice(0, 2)) * 60 + Number(t.slice(3, 5))

// "1 court 9:00–9:30 · 2 courts 9:30–10:30 · 1 court 10:30–11:00"
function summary(courts: CourtPlan[], from: string, to: string) {
  if (!from || !to || courts.some((c) => !c.from || !c.to)) return ''
  const points = [...new Set([from, to, ...courts.flatMap((c) => [c.from, c.to])])]
    .filter((t) => toMin(t) >= toMin(from) && toMin(t) <= toMin(to))
    .sort((a, b) => toMin(a) - toMin(b))
  const parts: string[] = []
  for (let i = 0; i < points.length - 1; i++) {
    const mid = (toMin(points[i]) + toMin(points[i + 1])) / 2
    const n = courts.filter((c) => toMin(c.from) <= mid && mid < toMin(c.to)).length
    const last = parts[parts.length - 1]
    const text = `${n} court${n === 1 ? '' : 's'}`
    if (last && last.startsWith(text + ' ')) parts[parts.length - 1] = last.replace(/–[^–]+$/, `–${points[i + 1]}`)
    else parts.push(`${text} ${points[i]}–${points[i + 1]}`)
  }
  return parts.join(' · ')
}

export function StartSession({ group, venue, busy, error, onStart }: {
  group: Group
  venue: string
  busy: boolean
  error: string | null
  onStart: (args: { p_planned_end_at: string; p_courts: object[]; autoFill: boolean; wait: number; plan: { rounds: boolean; minutes: number; autoExtend: boolean } }) => void
}) {
  const [from, setFrom] = useState(quarterNow)
  const [to, setTo] = useState('')
  const [courts, setCourts] = useState<CourtPlan[]>([])
  const [autoFill, setAutoFill] = useState(true)
  const [wait, setWait] = useState(0)
  const [rounds, setRounds] = useState(false)
  const [minutes, setMinutes] = useState(8)
  const [autoExtend, setAutoExtend] = useState(true)
  const [active, setActive] = useState<number | null>(null)

  // Defaults from the group's settings: usual number of courts and end time.
  useEffect(() => {
    Promise.all([
      supabase.from('group_settings').select('courts, default_end_time').eq('group_id', group.id).single(),
      supabase.from('players').select('id', { count: 'exact', head: true }).eq('group_id', group.id).eq('active', true).eq('is_guest', false),
    ]).then(([s, p]) => {
      const start = quarterNow()
      const twoHours = `${String(Math.min(23, Number(start.slice(0, 2)) + 2)).padStart(2, '0')}:${start.slice(3)}`
      // The usual end time, unless it has already passed today: then two hours from now.
      const usual = s.data?.default_end_time?.slice(0, 5)
      const end = usual && toMin(usual) > toMin(start) ? usual : twoHours
      setTo(end)
      setCourts(Array.from({ length: s.data?.courts ?? 2 }, () => ({ from: start, to: end, label: '', custom: false })))
      setActive(p.count ?? null)
    })
  }, [group.id])

  const update = (i: number, change: Partial<CourtPlan>) => setCourts((cs) => cs.map((c, j) => (j === i ? { ...c, ...change } : c)))
  // Courts not changed by hand follow the session time.
  function setSession(start: string, end: string) {
    setFrom(start)
    setTo(end)
    setCourts((cs) => cs.map((c) => (c.custom ? c : { ...c, from: start, to: end })))
  }
  const plan = summary(courts, from, to)

  // Same-day sessions: every time must be after the one before it.
  const valid = from && to && toMin(to) > toMin(from) && courts.length > 0 &&
    courts.every((c) => c.from && c.to && toMin(c.to) > toMin(c.from))

  // How many rounds fit: step through the session a round at a time, counting a round
  // whenever at least one court is open for all of it.
  const roundsFit = (() => {
    if (!valid) return 0
    let n = 0
    for (let t = toMin(from); t + minutes <= toMin(to); ) {
      const open = courts.some((c) => toMin(c.from) <= t && t + minutes <= toMin(c.to))
      if (open) { n++; t += minutes } else {
        const later = courts.map((c) => toMin(c.from)).filter((m) => m > t).sort((a, b) => a - b)[0]
        if (later === undefined) break
        t = later
      }
    }
    return n
  })()


  function start() {
    const base = new Date(atTime(from))
    // Times before the start time mean after midnight.
    const at = (t: string) => atTime(t, base)
    onStart({
      p_planned_end_at: at(to),
      p_courts: courts.map((c) => ({ opens_at: atTime(c.from, new Date(base.getTime() - 60000)), closes_at: at(c.to), label: c.label || null })),
      autoFill,
      wait,
      plan: { rounds, minutes, autoExtend },
    })
  }

  return (
    <section className="card">
      <h2>Today</h2>
      <p className="muted">No session running.{active !== null && ` ${active} players active.`}</p>

      <div className="label">Session time</div>
      <div className="row">
        <input type="time" aria-label="Session starts" value={from} onChange={(e) => setSession(e.target.value, to)} style={{ width: 'auto' }} />
        <span className="muted">to</span>
        <input type="time" aria-label="Session ends" value={to} onChange={(e) => setSession(from, e.target.value)} style={{ width: 'auto' }} />
      </div>

      <div className="label">{venue}s</div>
      <ul className="list">
        {courts.map((c, i) => (
          <li key={i} className="court-row">
            <input className="court-name" aria-label={`${venue} ${i + 1} name`} placeholder={`${venue} ${i + 1}`} value={c.label}
              onChange={(e) => update(i, { label: e.target.value })} maxLength={30} />
            <span className="row" style={{ gap: 6 }}>
              <input type="time" aria-label={`${venue} ${i + 1} opens`} value={c.from} onChange={(e) => update(i, { from: e.target.value, custom: true })} />
              <span className="muted">–</span>
              <input type="time" aria-label={`${venue} ${i + 1} closes`} value={c.to} onChange={(e) => update(i, { to: e.target.value, custom: true })} />
              {courts.length > 1 && (
                <button type="button" className="link" aria-label={`Remove ${venue.toLowerCase()} ${i + 1}`}
                  onClick={() => setCourts((cs) => cs.filter((_, j) => j !== i))}>✕</button>
              )}
            </span>
          </li>
        ))}
      </ul>
      <div className="row" style={{ marginTop: 8, flexWrap: 'wrap' }}>
        <button type="button" className="secondary" disabled={courts.length >= 12}
          onClick={() => setCourts((cs) => [...cs, { from, to, label: '', custom: false }])}>+ Add {venue.toLowerCase()}</button>
        <span className="note">{plan}</span>
      </div>
      {/0 courts/.test(plan) && (
        <p className="tag" style={{ marginTop: 8, whiteSpace: 'normal' }}>There's a gap with no {venue.toLowerCase()} open. Check the times.</p>
      )}
      <div>
      </div>

      <div className="label">Plan</div>
      <div className="seg">
        <button type="button" className={!rounds ? 'on' : ''} onClick={() => setRounds(false)}>Live</button>
        <button type="button" className={rounds ? 'on' : ''} onClick={() => setRounds(true)}>Planned rounds</button>
      </div>
      {!rounds ? (
        <>
          <label className="check" style={{ marginTop: 8 }}>
            <input type="checkbox" checked={autoFill} onChange={(e) => setAutoFill(e.target.checked)} />
            Fill {venue.toLowerCase()}s automatically when a game finishes or a {venue.toLowerCase()} opens
          </label>
          {autoFill && courts.length > 1 && (
            <WaitChoice venue={venue} value={wait} onChange={setWait} />
          )}
        </>
      ) : (
        <>
          <div className="row" style={{ marginTop: 8, flexWrap: 'wrap' }}>
            <span className="note">Round length</span>
            <select aria-label="Round length" value={minutes} onChange={(e) => setMinutes(Number(e.target.value))} style={{ width: 'auto' }}>
              {[6, 7, 8, 9, 10, 12, 15].map((m) => <option key={m} value={m}>{m} min</option>)}
            </select>
            <span className="note">{valid ? `${roundsFit} rounds fit ${from}–${to} with these ${venue.toLowerCase()} times` : ''}</span>
          </div>
          <label className="check" style={{ marginTop: 8 }}>
            <input type="checkbox" checked={autoExtend} onChange={(e) => setAutoExtend(e.target.checked)} />
            Keep planning until {venue.toLowerCase()}s close
          </label>
          <p className="note" style={{ marginTop: 6 }}>Each round starts on every open {venue.toLowerCase()} together and follows the {venue.toLowerCase()} times.</p>
        </>
      )}

      {error && <p className="error" style={{ marginTop: 12 }}>{error}</p>}
      <div style={{ marginTop: 16 }}>
        <button type="button" disabled={busy || !valid} onClick={start}>Start session</button>
      </div>
    </section>
  )
}

// When a court frees up: refill straight away (default, BR-09 item 9) or wait for the
// other court so both refill together, for at most 5, 10 or 15 minutes.
export function WaitChoice({ venue, value, onChange, disabled }: { venue: string; value: number; onChange: (m: number) => void; disabled?: boolean }) {
  return (
    <div className="row" style={{ marginTop: 8, flexWrap: 'wrap' }}>
      <span className="note">When a {venue.toLowerCase()} frees up</span>
      <select aria-label={`When a ${venue.toLowerCase()} frees up`} value={value} disabled={disabled}
        onChange={(e) => onChange(Number(e.target.value))} style={{ width: 'auto' }}>
        <option value={0}>Refill straight away</option>
        <option value={5}>Wait for the other {venue.toLowerCase()}, up to 5 min</option>
        <option value={10}>Wait for the other {venue.toLowerCase()}, up to 10 min</option>
        <option value={15}>Wait for the other {venue.toLowerCase()}, up to 15 min</option>
      </select>
    </div>
  )
}
