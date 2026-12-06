// The players' board: what anyone with the group's link sees, no login.
// Everything comes from one database function, get_board, which returns operational
// information only (BR-01, BR-06): courts, who's next, resting, scores, fairness.
// Never add skill information here.
import { Component, lazy, Suspense, useCallback, useEffect, useState, type ReactNode } from 'react'
import { supabase } from '../lib/supabase'
import { useBoardSignal } from '../lib/useBoardSignal'
import type { BoardData as Board } from '../lib/board'
import { CopyToChat } from './CopyToChat'
import { BoardStats } from './Stats'
import { CourtTile, type TileState } from './CourtTile'
import { Bench } from './Bench'
import { PlanLanes } from './PlanLanes'
import { Scoreboard } from './Scoreboard'
import { courtName, sideText } from '../lib/board'
import { clock, minutesSince } from '../lib/time'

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

export function Board({ code }: { code: string }) {
  const [board, setBoard] = useState<Board | null>(null)
  const [state, setState] = useState<'loading' | 'ready' | 'not-found' | 'error'>('loading')
  const [now, setNow] = useState(() => Date.now())
  const [threeD, setThreeD] = useState(read3d)
  const [threeDFailed, setThreeDFailed] = useState(false)
  const [tv, setTv] = useState(false)
  const closeTv = useCallback(() => setTv(false), [])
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

  const venue = board.format.venue_word
  const live = board.session?.live
  const perGame = board.format.players_per_side * 2

  return (
    <>
      {tv && <Scoreboard board={board} now={now} onClose={closeTv} />}
      <header className="page-head">
        <div>
          <div className="eyebrow">Court Coordinator</div>
          <h1>{board.group.name}</h1>
          <p className="muted" style={{ margin: 0 }}>
            {live && board.session
              ? <>Started {clock(board.session.started_at)}{board.session.planned_end_at && <> · ends {clock(board.session.planned_end_at)}</>}</>
              : 'No session running right now.'}
          </p>
        </div>
        <div className="head-actions">
          <CopyToChat code={code} />
          {live && board.courts.length > 0 && (
            <>
              <button type="button" className="secondary" aria-pressed={threeD} onClick={toggle3d}>{threeD ? 'Hide 3D' : '3D'}</button>
              <button type="button" className="secondary" onClick={() => setTv(true)}>TV</button>
            </>
          )}
        </div>
      </header>

      <div className="split">
        <div className="split-main">
          {live && (
            <section className="card">
              {threeDFailed && <p className="note">3D view isn't available on this device right now.</p>}
              {threeD && board.courts.length > 0 && (
                <Guard onFail={fail3d}>
                  <Suspense fallback={<p className="muted">Loading 3D…</p>}>
                    <Court3D courts={board.courts} venue={venue} perSide={board.format.players_per_side} now={now} onFail={fail3d} />
                  </Suspense>
                  <p className="note">Drag to turn · pinch or scroll to zoom. Shirt colour shows the side of the net.</p>
                </Guard>
              )}
              {board.courts.length === 0 && <p className="muted">No {venue}s open right now.</p>}
              <div className="tiles">
                {board.courts.map((c) => {
                  const opensLater = new Date(c.opens_at).getTime() > now
                  const st: TileState = c.sides ? 'playing' : opensLater ? 'opens' : c.waiting_until ? 'waiting' : 'free'
                  return (
                    <CourtTile key={c.court} name={courtName(c, venue)} state={st} sides={c.sides}
                      meta={c.sides && c.started_at ? `${minutesSince(c.started_at, now)} min${c.closing ? ' · last game' : ''}`
                        : c.closes_at && !opensLater ? `until ${clock(c.closes_at)}` : undefined}
                      note={opensLater ? `Opens ${clock(c.opens_at)}`
                        : c.waiting_until ? <>Waiting for the other {venue}<br />starts by {clock(c.waiting_until)}</>
                        : 'Free'} />
                  )
                })}
              </div>
              {!board.plan && (
                <Bench names={board.next_up} perGame={perGame} resting={board.resting} leaving={board.leaving} venue={venue} />
              )}
            </section>
          )}

          {live && board.plan && (
            <section className="card">
              <h2>Planned rounds</h2>
              <PlanLanes board={board} />
              {(board.resting.length > 0 || board.leaving.length > 0) && (
                <p className="note" style={{ marginTop: 8 }}>
                  {[...board.resting.map((r) => `${r.name} resting`), ...board.leaving.map((l) => `${l.name} leaves ${clock(l.leaves_at)}`)].join(' · ')}
                </p>
              )}
            </section>
          )}
        </div>

        <aside className="split-side">
          {board.fairness.length > 0 && (
            <section className="card">
              <h2>Games so far</h2>
              <table className="table compact">
                <thead>
                  <tr><th>Player</th><th>Games</th><th>Waited</th><th>Partners</th></tr>
                </thead>
                <tbody>
                  {board.fairness.map((f) => (
                    <tr key={f.name}>
                      <td>{f.name}</td>
                      <td className="num">{f.games}</td>
                      <td className="num">{f.waited_min} min</td>
                      <td className="num">{f.partners}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </section>
          )}

          {board.recent_results.length > 0 && (
            <section className="card">
              <h2>Recent scores</h2>
              <ul className="list">
                {board.recent_results.map((r) => (
                  <li key={r.ended_at}>
                    <span>{sideText(r.sides[0])} <span className="muted">v</span> {sideText(r.sides[1])}</span>
                    <span className="num">{(r.sets ?? []).map(([a, b]) => `${a}–${b}`).join(', ')}</span>
                  </li>
                ))}
              </ul>
            </section>
          )}

          <BoardStats code={code} />
        </aside>
      </div>
    </>
  )
}
