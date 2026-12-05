// The players' board: what anyone with the group's link sees, no login.
// Everything comes from one database function, get_board, which returns operational
// information only (BR-01, BR-06): courts, who's next, resting, scores, fairness.
// Never add skill information here.
import { useEffect, useState } from 'react'
import { supabase } from '../lib/supabase'

type Board = {
  group: { name: string }
  format: { name: string; sport: string; venue_word: string; players_per_side: number }
  session: { live: boolean; started_at: string; planned_end_at: string | null; court_count: number } | null
  courts: { court: number; started_at: string; sides: string[][] }[]
  next_up: string[]
  resting: { name: string; status: 'rest1' | 'rest2' | 'break' }[]
  leaving: { name: string; leaves_at: string }[]
  recent_results: { ended_at: string; sets: [number, number][] | null; sides: string[][] }[]
  fairness: { name: string; games: number; waited_min: number; partners: number; carry: number }[]
}

const REFRESH_SECONDS = 10

const capital = (word: string) => word.charAt(0).toUpperCase() + word.slice(1)
const side = (names: string[] | null) => (names ?? []).join(' & ')
const clock = (iso: string) => new Date(iso).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })
const minutesSince = (iso: string, now: number) => Math.max(0, Math.floor((now - new Date(iso).getTime()) / 60000))
const restLabel = { rest1: 'Resting 1 game', rest2: 'Resting 2 games', break: 'On a break' }

export function Board({ code }: { code: string }) {
  const [board, setBoard] = useState<Board | null>(null)
  const [state, setState] = useState<'loading' | 'ready' | 'not-found' | 'error'>('loading')
  const [now, setNow] = useState(() => Date.now())

  // Read the board now and every few seconds. Live push updates come in a later step.
  useEffect(() => {
    let current = true
    async function load() {
      const { data, error } = await supabase.rpc('get_board', { p_join_code: code })
      if (!current) return
      if (error) setState('error')
      else if (!data) setState('not-found')
      else {
        setBoard(data as Board)
        setState('ready')
      }
      setNow(Date.now())
    }
    load()
    const timer = setInterval(load, REFRESH_SECONDS * 1000)
    const onVisible = () => document.visibilityState === 'visible' && load()
    document.addEventListener('visibilitychange', onVisible)
    return () => {
      current = false
      clearInterval(timer)
      document.removeEventListener('visibilitychange', onVisible)
    }
  }, [code])

  if (state === 'loading') return <p className="muted">Loading…</p>
  if (state === 'not-found') return <p>This link doesn't match a group. Ask your organizer for the current link.</p>
  if (state === 'error' || !board) return <p className="error">Can't reach the board right now. It will retry.</p>

  const venue = capital(board.format.venue_word)
  const live = board.session?.live

  return (
    <>
      <h2 style={{ marginTop: 8 }}>{board.group.name}</h2>
      {!live && <p className="muted">No session running right now.</p>}
      {live && board.session && (
        <p className="muted">
          Started {clock(board.session.started_at)}
          {board.session.planned_end_at && <> · ends {clock(board.session.planned_end_at)}</>}
        </p>
      )}

      {live && (
        <section className="card">
          <h2>On {board.format.venue_word}</h2>
          {board.courts.length === 0 && <p className="muted">Nobody on {board.format.venue_word} right now.</p>}
          <ul className="list">
            {board.courts.map((c) => (
              <li key={c.court}>
                <span>
                  <strong>{venue} {c.court}</strong>
                  <br />
                  {side(c.sides[0])} <span className="muted">vs</span> {side(c.sides[1])}
                </span>
                <span className="muted">{minutesSince(c.started_at, now)} min</span>
              </li>
            ))}
          </ul>
        </section>
      )}

      {live && (
        <section className="card">
          <h2>Next up</h2>
          {board.next_up.length === 0 ? (
            <p className="muted">Everyone is on {board.format.venue_word}.</p>
          ) : (
            <ol style={{ margin: 0, paddingLeft: 20 }}>
              {board.next_up.map((n) => <li key={n}>{n}</li>)}
            </ol>
          )}
          {board.resting.length > 0 && (
            <p className="muted" style={{ marginTop: 12 }}>
              {board.resting.map((r) => `${r.name} (${restLabel[r.status]})`).join(' · ')}
            </p>
          )}
          {board.leaving.length > 0 && (
            <p className="muted">
              Leaving: {board.leaving.map((l) => `${l.name} at ${clock(l.leaves_at)}`).join(' · ')}
            </p>
          )}
        </section>
      )}

      {board.recent_results.length > 0 && (
        <section className="card">
          <h2>Recent scores</h2>
          <ul className="list">
            {board.recent_results.map((r) => (
              <li key={r.ended_at}>
                <span>{side(r.sides[0])} <span className="muted">vs</span> {side(r.sides[1])}</span>
                <span>{(r.sets ?? []).map(([a, b]) => `${a}–${b}`).join(', ')}</span>
              </li>
            ))}
          </ul>
        </section>
      )}

      {board.fairness.length > 0 && (
        <section className="card">
          <h2>Games so far</h2>
          <table className="table">
            <thead>
              <tr><th>Player</th><th>Games</th><th>Waited</th><th>Partners</th></tr>
            </thead>
            <tbody>
              {board.fairness.map((f) => (
                <tr key={f.name}>
                  <td>{f.name}</td>
                  <td>{f.games}</td>
                  <td>{f.waited_min} min</td>
                  <td>{f.partners}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </section>
      )}

      <p className="muted" style={{ marginTop: 16, fontSize: '0.85rem' }}>Updates every {REFRESH_SECONDS} seconds.</p>
    </>
  )
}
