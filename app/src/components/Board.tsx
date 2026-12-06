// The players' board: what anyone with the group's link sees, no login.
// Everything comes from one database function, get_board, which returns operational
// information only (BR-01, BR-06): courts, who's next, resting, scores, fairness.
// Never add skill information here.
import { Component, lazy, Suspense, useEffect, useState, type ReactNode } from 'react'
import { supabase } from '../lib/supabase'
import { useBoardSignal } from '../lib/useBoardSignal'
import type { BoardData as Board } from '../lib/board'
import { CopyToChat } from './CopyToChat'
import { BoardStats } from './Stats'

// The 3D view is a separate download, fetched only when someone switches it on.
const Court3D = lazy(() => import('./Court3D'))

// Remembered per phone (BR-11). Private browsing just doesn't remember.
function read3d() {
  try { return localStorage.getItem('cc.3d') === 'on' } catch { return false }
}
function save3d(on: boolean) {
  try { localStorage.setItem('cc.3d', on ? 'on' : 'off') } catch { /* not remembered */ }
}

// If the 3D view throws while drawing, show the list instead (BR-13: never block the app).
class Guard extends Component<{ onFail: () => void; children: ReactNode }, { failed: boolean }> {
  state = { failed: false }
  static getDerivedStateFromError() { return { failed: true } }
  componentDidCatch() { this.props.onFail() }
  render() { return this.state.failed ? null : this.props.children }
}

const capital = (word: string) => word.charAt(0).toUpperCase() + word.slice(1)
const side = (names: string[] | null) => (names ?? []).join(' & ')
const clock = (iso: string) => new Date(iso).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })
const minutesSince = (iso: string, now: number) => Math.max(0, Math.floor((now - new Date(iso).getTime()) / 60000))
const restLabel = { rest1: 'Resting 1 game', rest2: 'Resting 2 games', break: 'On a break' }

export function Board({ code }: { code: string }) {
  const [board, setBoard] = useState<Board | null>(null)
  const [state, setState] = useState<'loading' | 'ready' | 'not-found' | 'error'>('loading')
  const [now, setNow] = useState(() => Date.now())
  const [threeD, setThreeD] = useState(read3d)
  const [threeDFailed, setThreeDFailed] = useState(false)
  const toggle3d = () => { setThreeD((v) => { save3d(!v); return !v }); setThreeDFailed(false) }
  const fail3d = () => { setThreeD(false); setThreeDFailed(true) }

  const [version, setVersion] = useState(0)
  // Re-read whenever the database signals a change (and on a slow timer as a backup).
  useBoardSignal(code, () => setVersion((v) => v + 1))
  // A clock tick so on-court timers move between updates.
  useEffect(() => {
    const t = setInterval(() => setNow(Date.now()), 30000)
    return () => clearInterval(t)
  }, [])

  useEffect(() => {
    let current = true
    supabase.rpc('get_board', { p_join_code: code }).then(({ data, error }) => {
      if (!current) return
      if (error) setState('error')
      else if (!data) setState('not-found')
      else {
        setBoard(data as Board)
        setState('ready')
      }
      setNow(Date.now())
    })
    return () => {
      current = false
    }
  }, [code, version])

  if (state === 'loading') return <p className="muted">Loading…</p>
  if (state === 'not-found') return <p>This link doesn't match a group. Ask your organizer for the current link.</p>
  if (state === 'error' || !board) return <p className="error">Can't reach the board right now. It will retry.</p>

  const venue = capital(board.format.venue_word)
  const live = board.session?.live

  return (
    <>
      <h2 style={{ marginTop: 8 }}>{board.group.name}</h2>
      {!live && <p className="muted">No session running right now.</p>}
      <div style={{ margin: '8px 0' }}><CopyToChat code={code} /></div>
      {live && board.session && (
        <p className="muted">
          Started {clock(board.session.started_at)}
          {board.session.planned_end_at && <> · ends {clock(board.session.planned_end_at)}</>}
        </p>
      )}

      {live && (
        <section className="card">
          <div className="spread">
            <h2>On {board.format.venue_word}</h2>
            {board.courts.length > 0 && (
              <button type="button" className="link" onClick={toggle3d}>{threeD ? 'Hide 3D' : '3D view'}</button>
            )}
          </div>
          {threeDFailed && <p className="note">3D view isn't available on this device right now.</p>}
          {threeD && board.courts.length > 0 && (
            <Guard onFail={fail3d}>
              <Suspense fallback={<p className="muted">Loading 3D…</p>}>
                <Court3D courts={board.courts} venue={board.format.venue_word} perSide={board.format.players_per_side} now={now} onFail={fail3d} />
              </Suspense>
              <p className="note">Drag to turn · pinch or scroll to zoom. Shirt colour shows the side of the net.</p>
            </Guard>
          )}
          {board.courts.length === 0 && <p className="muted">No {board.format.venue_word}s open right now.</p>}
          <ul className="list">
            {board.courts.map((c) => {
              const name = c.label || `${venue} ${c.court}`
              const opensLater = new Date(c.opens_at).getTime() > now
              return (
                <li key={c.court}>
                  <span>
                    <strong>{name}</strong>
                    <br />
                    {c.sides ? (
                      <>{side(c.sides[0])} <span className="muted">vs</span> {side(c.sides[1])}</>
                    ) : (
                      <span className="muted">{opensLater ? `Opens ${clock(c.opens_at)}`
                        : c.waiting_until ? `Waiting for the other ${board.format.venue_word} · starts by ${clock(c.waiting_until)}`
                        : 'Free'}</span>
                    )}
                  </span>
                  <span className="muted" style={{ textAlign: 'right' }}>
                    {c.started_at && <>{minutesSince(c.started_at, now)} min<br /></>}
                    {c.closing ? 'Last game' : c.closes_at && !opensLater ? `Until ${clock(c.closes_at)}` : ''}
                  </span>
                </li>
              )
            })}
          </ul>
        </section>
      )}

      {live && board.plan && (
        <section className="card">
          <h2>Planned rounds</h2>
          <p className="muted">
            {board.plan.current_round ? `Round ${board.plan.current_round}` : 'Round 1 next'}
            {board.plan.total_rounds ? ` of ${board.plan.total_rounds}` : ''}
            {board.plan.next[0] && <> · next round about {clock(board.plan.next[0].start)}</>}
          </p>
          {board.plan.next.map((r) => (
            <div key={r.round} style={{ marginTop: 10 }}>
              <strong>Round {r.round}</strong>
              <ul className="list">
                {r.games.map((g) => (
                  <li key={g.court}>
                    <span>
                      <span className="muted">{g.label || `${venue} ${g.court}`}: </span>
                      {side(g.sides[0])} <span className="muted">vs</span> {side(g.sides[1])}
                    </span>
                  </li>
                ))}
              </ul>
              {r.sitting && r.sitting.length > 0 && <p className="note">Sitting out: {r.sitting.join(', ')}</p>}
            </div>
          ))}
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

      <BoardStats code={code} />
    </>
  )
}
