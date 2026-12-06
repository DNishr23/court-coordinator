// Planned rounds: the plan as court lanes (a list on phones), the round on court, and starting the next round.
// The plan is worked out by the database (same match engine as live play). Team strength
// shows only while the tier code is unlocked (BR-03, BR-04).
import { useEffect, useState } from 'react'
import { supabase } from '../lib/supabase'
import { useSkill } from '../lib/useSkill'
import { clock, minutesUntil } from '../lib/time'
import type { SessionCourt } from './Courts'

type Planned = {
  round_no: number
  court_no: number
  planned_start: string
  side1: number[]
  side2: number[]
  status: 'planned' | 'started' | 'done'
}

type Strength = { round_no: number; court_no: number; side1: number; side2: number }

export function RoundsPanel({ sessionId, courts, venue, nameOf, present, gamesOnCourt, busy, act, now, version }: {
  sessionId: number
  courts: SessionCourt[]
  venue: string
  nameOf: (id: number) => string
  present: number[] // players here today (not Out), for "sitting out"
  gamesOnCourt: number
  busy: boolean
  act: (fn: string, args: Record<string, unknown>) => void
  now: number
  version: number
}) {
  const skill = useSkill()
  const [plan, setPlan] = useState<Planned[]>([])
  const [strength, setStrength] = useState<Strength[]>([])

  useEffect(() => {
    let current = true
    supabase
      .from('planned_games')
      .select('round_no, court_no, planned_start, side1, side2, status')
      .eq('session_id', sessionId)
      .order('round_no')
      .order('court_no')
      .then(({ data }) => { if (current) setPlan((data ?? []) as Planned[]) })
    return () => { current = false }
  }, [sessionId, version])

  useEffect(() => {
    if (!skill.unlocked) return
    let current = true
    supabase.rpc('get_plan_strength', { p_session: sessionId }).then(({ data }) => {
      if (current) setStrength((data ?? []) as Strength[])
    })
    return () => { current = false }
  }, [sessionId, version, skill.unlocked])

  const rounds = [...new Set(plan.map((p) => p.round_no))]
  const courtNos = [...new Set(plan.map((p) => p.court_no))].sort((a, b) => a - b)
  const label = (n: number) => courts.find((c) => c.court_no === n)?.label || `${venue} ${n}`
  const statusOf = (r: number) => plan.find((p) => p.round_no === r)?.status ?? 'planned'
  const current = Math.max(0, ...plan.filter((p) => p.status !== 'planned').map((p) => p.round_no))
  const next = plan.find((p) => p.status === 'planned')?.round_no
  const startOf = (r: number) => plan.find((p) => p.round_no === r)?.planned_start ?? ''
  const team = (ids: number[]) => ids.map(nameOf).join(' & ')
  const lastClose = courts.reduce<string | null>((m, c) => (c.closes_at && (!m || c.closes_at > m) ? c.closes_at : m), null)

  return (
    <div className="rounds" style={{ marginTop: 16 }}>
      <div className="spread" style={{ margin: '4px 0 10px', flexWrap: 'wrap' }}>
        <strong>
          {gamesOnCourt > 0 && current ? `Round ${current} is on ${venue.toLowerCase()}` :
            current ? `Round ${current} done` : 'Ready for round 1'}
        </strong>
        {next ? (
          <button type="button" disabled={busy || gamesOnCourt > 0} onClick={() => act('start_round', { p_session: sessionId })}>
            Start round {next}
          </button>
        ) : null}
      </div>
      {next && gamesOnCourt > 0 && (
        <p className="note">Round {next} starts once every game on {venue.toLowerCase()} is finished.</p>
      )}

      {!next && gamesOnCourt === 0 && (
        <div className="tag" style={{ display: 'block', whiteSpace: 'normal', padding: '8px 10px', borderRadius: 8, marginBottom: 10 }}>
          <strong>Planned rounds done</strong>
          {lastClose && <> · {venue.toLowerCase()}s close in {minutesUntil(lastClose, now)} min</>}
          <div className="row" style={{ marginTop: 8, flexWrap: 'wrap' }}>
            <button type="button" disabled={busy} onClick={() => act('plan_more', { p_session: sessionId, p_rounds: 1 })}>Plan 1 more round</button>
            <button type="button" className="secondary" disabled={busy} onClick={() => act('set_plan_mode', { p_session: sessionId, p_mode: 'live' })}>Switch to live</button>
          </div>
        </div>
      )}

      {/* Wider screens: court lanes. One row per court, rounds left to right. */}
      {rounds.length > 0 && (
        <div className="plan-scroll lanes-scroll">
          <table className="lanes">
            <thead>
              <tr>
                <th />
                {rounds.map((r) => {
                  const st = statusOf(r)
                  const done = st === 'done' || (st === 'started' && gamesOnCourt === 0)
                  return <th key={r}>Round {r}{done ? ' ✓' : ''}<span className="sub">{clock(startOf(r))}</span></th>
                })}
              </tr>
            </thead>
            <tbody>
              {courtNos.map((n) => (
                <tr key={n}>
                  <th scope="row">{label(n)}</th>
                  {rounds.map((r) => {
                    const g = plan.find((x) => x.round_no === r && x.court_no === n)
                    const st = statusOf(r)
                    const cls = st === 'started' && gamesOnCourt > 0 ? 'on' : st === 'done' || st === 'started' ? 'done' : ''
                    const s = strength.find((x) => x.round_no === r && x.court_no === n)
                    return (
                      <td key={r} className={cls}>
                        {g ? <>{team(g.side1)} <i>v</i> {team(g.side2)}
                          {skill.unlocked && s && <span className="str">{s.side1}–{s.side2}</span>}</>
                          : <em className="muted">not open</em>}
                      </td>
                    )
                  })}
                </tr>
              ))}
              <tr className="sitting">
                <th scope="row">Sitting out</th>
                {rounds.map((r) => {
                  const playing = new Set(plan.filter((p) => p.round_no === r).flatMap((g) => [...g.side1, ...g.side2]))
                  const sitting = present.filter((id) => !playing.has(id)).map(nameOf).sort()
                  return <td key={r}>{sitting.join(', ') || 'nobody'}</td>
                })}
              </tr>
            </tbody>
          </table>
        </div>
      )}

      {/* Phones: one block per round instead of a wide table. */}
      {rounds.length > 0 && (
        <ol className="plan-list">
          {rounds.map((r) => {
            const games = plan.filter((p) => p.round_no === r)
            const playing = new Set(games.flatMap((g) => [...g.side1, ...g.side2]))
            const sitting = present.filter((id) => !playing.has(id)).map(nameOf).sort()
            const state = statusOf(r)
            const cls = state === 'done' || (state === 'started' && gamesOnCourt === 0) ? 'done' : state === 'started' ? 'now' : ''
            return (
              <li key={r} className={cls}>
                <div className="spread"><strong>Round {r}{cls === 'done' ? ' ✓' : ''}</strong><span className="muted">{clock(startOf(r))}</span></div>
                {games.map((g) => {
                  const st = strength.find((x) => x.round_no === r && x.court_no === g.court_no)
                  return (
                    <div key={g.court_no}>
                      <span className="muted">{label(g.court_no)}: </span>{team(g.side1)} <span className="muted">v</span> {team(g.side2)}
                      {skill.unlocked && st && <span className="str">{st.side1}–{st.side2}</span>}
                    </div>
                  )
                })}
                <div className="note">Sitting out: {sitting.join(', ') || 'nobody'}</div>
              </li>
            )
          })}
        </ol>
      )}

      <div className="row" style={{ marginTop: 10, flexWrap: 'wrap' }}>
        {next && (
          <button type="button" className="secondary" disabled={busy} onClick={() => act('replan', { p_session: sessionId })}>
            Re-plan from round {next}
          </button>
        )}
        <button type="button" className="link" disabled={busy} onClick={() => act('set_plan_mode', { p_session: sessionId, p_mode: 'live' })}>
          Switch to live
        </button>
      </div>
      <p className="note" style={{ marginTop: 6 }}>
        Re-plan after someone arrives, leaves or rests, or a {venue.toLowerCase()} changes. Starting a round also re-plans
        by itself if someone in it isn't available. Rounds already played stay as they are.
      </p>
    </div>
  )
}
