// TV mode: the board as a dark scoreboard for a TV or laptop at the hall, readable from
// across the room. Same data as the board (get_board), so no skill information (BR-01).
// "Next on" per court is only known in planned rounds; in live play the engine picks
// when a court frees up, so the scoreboard shows the queue instead.
import { useEffect, useRef, useState } from 'react'
import { courtName, sideText, type BoardData } from '../lib/board'
import { clock, minutesSince } from '../lib/time'

export function Scoreboard({ board, now, onClose }: { board: BoardData; now: number; onClose: () => void }) {
  const ref = useRef<HTMLDivElement>(null)
  const [tick, setTick] = useState(now)
  const venue = board.format.venue_word
  const perGame = board.format.players_per_side * 2

  // Full screen when the browser allows it; Esc or the button leaves.
  useEffect(() => {
    const el = ref.current
    el?.requestFullscreen?.().catch(() => { /* not allowed: stays as a full-window overlay */ })
    const key = (e: KeyboardEvent) => { if (e.key === 'Escape') onClose() }
    const left = () => { if (!document.fullscreenElement) onClose() }
    const t = setInterval(() => setTick(Date.now()), 15000)
    window.addEventListener('keydown', key)
    document.addEventListener('fullscreenchange', left)
    return () => {
      window.removeEventListener('keydown', key)
      document.removeEventListener('fullscreenchange', left)
      clearInterval(t)
      if (document.fullscreenElement) document.exitFullscreen().catch(() => {})
    }
  }, [onClose])

  const at = Math.max(now, tick)
  const nextRound = board.plan?.next[0]
  const live = board.session?.live

  return (
    <div className="tv" ref={ref} role="dialog" aria-label="Scoreboard">
      <div className="tv-head">
        <span className="tv-group">{board.group.name}</span>
        <span className="tv-clock">{clock(new Date(at).toISOString())}</span>
        <button type="button" className="tv-exit" onClick={onClose}>Exit TV</button>
      </div>
      {!live ? (
        <p className="tv-empty">No session running right now.</p>
      ) : (
        <>
          <div className="tv-row tv-labels">
            <span>{venue}</span><span>Playing</span><span>{nextRound ? `Round ${nextRound.round}` : 'Next on'}</span><span>Time</span>
          </div>
          {board.courts.map((c) => {
            const planned = nextRound?.games.find((g) => g.court === c.court)
            const opensLater = new Date(c.opens_at).getTime() > at
            return (
              <div className="tv-row" key={c.court}>
                <span className="tv-court">{courtName(c, venue)}</span>
                <span>{c.sides ? <>{sideText(c.sides[0])} <i>v</i> {sideText(c.sides[1])}</> :
                  <em>{opensLater ? `opens ${clock(c.opens_at)}` : c.waiting_until ? 'waiting for the other court' : 'free'}</em>}</span>
                <span className="tv-next">{planned ? <>{sideText(planned.sides[0])} <i>v</i> {sideText(planned.sides[1])}</> : ''}</span>
                <span className="tv-time">
                  {c.sides && c.started_at ? `${minutesSince(c.started_at, at)} min`
                    : c.waiting_until ? `by ${clock(c.waiting_until)}` : ''}
                  {c.closing ? ' · last' : ''}
                </span>
              </div>
            )
          })}
          {!nextRound && board.next_up.length > 0 && (
            <div className="tv-queue">
              <span className="tv-label">Next on</span>
              {board.next_up.map((n, i) => <span key={n} className={i < perGame ? 'tv-chip next' : 'tv-chip'}>{n}</span>)}
            </div>
          )}
          {nextRound?.sitting && nextRound.sitting.length > 0 && (
            <p className="tv-foot">Sitting out round {nextRound.round}: {nextRound.sitting.join(', ')}</p>
          )}
        </>
      )}
      {board.recent_results[0] && (
        <p className="tv-foot">
          Last: {sideText(board.recent_results[0].sides[0])} {(board.recent_results[0].sets ?? []).map(([a, b]) => `${a}–${b}`).join(', ')} {sideText(board.recent_results[0].sides[1])}
          {board.resting.length > 0 && <> · {board.resting.map((r) => r.name).join(', ')} resting</>}
          {board.leaving.length > 0 && <> · {board.leaving.map((l) => `${l.name} leaves ${clock(l.leaves_at)}`).join(', ')}</>}
        </p>
      )}
    </div>
  )
}
