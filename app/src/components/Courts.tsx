// The courts during a session: who's on, what's opening or closing, and changes on the day
// (add a court, move its times, rename it, close it after the game or straight away).
import { useState } from 'react'
import { clock, hhmm, atTime, minutesUntil, minutesSince } from '../lib/time'

export type SessionCourt = {
  court_no: number
  label: string | null
  opens_at: string
  closes_at: string | null
  closing_after_game: boolean
}

export type CourtGame = {
  id: number
  court_no: number
  started_at: string
  game_players: { player_id: number; side: number; slot: number; left_at: string | null }[]
}

type Act = (fn: string, args: Record<string, unknown>) => void

export function Courts({ sessionId, courts, games, venue, nameOf, waiting, perGame, busy, act, now, rounds = false, waits = {} }: {
  sessionId: number
  courts: SessionCourt[]
  games: CourtGame[]
  venue: string
  nameOf: (id: number) => string
  waiting: number
  perGame: number
  busy: boolean
  act: Act
  now: number
  rounds?: boolean // planned rounds: courts fill by round, not one at a time
  waits?: Record<number, string> // free courts waiting for the other court, until when
}) {
  // Court changes (edit, add, show closed) stay tucked away behind "Change courts"
  // once the session is running, so the court cards stay simple.
  const [manage, setManage] = useState(false)
  const [editing, setEditing] = useState<number | null>(null)
  const [showClosed, setShowClosed] = useState(false)
  const name = (c: SessionCourt) => c.label || `${venue} ${c.court_no}`
  const closed = (c: SessionCourt) => !!c.closes_at && new Date(c.closes_at).getTime() <= now
  const shown = courts.filter((c) => showClosed || !closed(c) || games.some((g) => g.court_no === c.court_no))
  const closedCount = courts.length - courts.filter((c) => !closed(c) || games.some((g) => g.court_no === c.court_no)).length

  return (
    <>
      <ul className="list">
        {shown.map((c) => {
          const game = games.find((g) => g.court_no === c.court_no)
          const notOpen = new Date(c.opens_at).getTime() > now
          return (
            <li key={c.court_no} style={{ display: 'block' }}>
              <div className="spread">
                <span>
                  <strong>{name(c)}</strong>{' '}
                  {manage && (
                    <button type="button" className="link" style={{ padding: '0 4px' }}
                      onClick={() => setEditing(editing === c.court_no ? null : c.court_no)}>
                      {editing === c.court_no ? 'Done' : 'Edit'}
                    </button>
                  )}
                </span>
                <CourtTag court={c} game={!!game} notOpen={notOpen} closed={closed(c)} now={now} waitUntil={game ? undefined : waits[c.court_no]} venue={venue} />
              </div>
              {game && <GameRow key={game.id} game={game} nameOf={nameOf} busy={busy} act={act} now={now} />}
              {!rounds && !game && !notOpen && !closed(c) && !c.closing_after_game && (
                <div className="row" style={{ marginTop: 6 }}>
                  <button type="button" className="secondary" disabled={busy || waiting < perGame}
                    onClick={() => act('fill_court', { p_session: sessionId, p_court: c.court_no })}>
                    {waiting < perGame ? `Need ${perGame} waiting` : 'Fill now'}
                  </button>
                </div>
              )}
              {manage && editing === c.court_no && <EditCourt sessionId={sessionId} court={c} hasGame={!!game} busy={busy} act={act} />}
            </li>
          )
        })}
      </ul>
      <div className="row" style={{ marginTop: 10, flexWrap: 'wrap' }}>
        {!manage ? (
          <button type="button" className="link" style={{ paddingLeft: 0 }} onClick={() => setManage(true)}>
            Change {venue.toLowerCase()}s
          </button>
        ) : (
          <>
            <button type="button" className="secondary" disabled={busy || courts.length >= 12}
              onClick={() => act('add_court', { p_session: sessionId })}>+ Add {venue.toLowerCase()} now</button>
            {closedCount > 0 && (
              <button type="button" className="link" onClick={() => setShowClosed((v) => !v)}>
                {showClosed ? 'Hide closed' : `Show closed (${closedCount})`}
              </button>
            )}
            <button type="button" className="link" onClick={() => { setManage(false); setEditing(null); setShowClosed(false) }}>Done</button>
          </>
        )}
      </div>
    </>
  )
}

function CourtTag({ court, game, notOpen, closed, now, waitUntil, venue }: { court: SessionCourt; game: boolean; notOpen: boolean; closed: boolean; now: number; waitUntil?: string; venue: string }) {
  if (waitUntil && new Date(waitUntil).getTime() > now)
    return <span className="tag">Waiting for the other {venue.toLowerCase()} · by {clock(waitUntil)}</span>
  if (notOpen) return <span className="tag">Opens {clock(court.opens_at)} · in {minutesUntil(court.opens_at, now)} min</span>
  if (court.closing_after_game) return <span className="tag">Closes after this game</span>
  if (closed && !game) return <span className="muted">Closed</span>
  if (court.closes_at && minutesUntil(court.closes_at, now) <= 10) return <span className="tag">Closes {clock(court.closes_at)}</span>
  return <span className="muted">{clock(court.opens_at)}–{court.closes_at ? clock(court.closes_at) : 'end'}</span>
}

function EditCourt({ sessionId, court, hasGame, busy, act }: { sessionId: number; court: SessionCourt; hasGame: boolean; busy: boolean; act: Act }) {
  const [label, setLabel] = useState(court.label ?? '')
  const [from, setFrom] = useState(hhmm(court.opens_at))
  const [to, setTo] = useState(hhmm(court.closes_at))

  function save() {
    const opens = atTime(from, new Date(new Date(court.opens_at).getTime() - 12 * 3600 * 1000))
    act('set_court', {
      p_session: sessionId, p_court: court.court_no,
      p_opens_at: opens, p_closes_at: to ? atTime(to, new Date(opens)) : null, p_label: label || null,
    })
  }

  return (
    <div className="edit-court">
      <input aria-label="Name" placeholder="Name, e.g. Court 5" value={label} onChange={(e) => setLabel(e.target.value)} maxLength={30} />
      <div className="row" style={{ marginTop: 6, gap: 6 }}>
        <input type="time" aria-label="Opens" value={from} onChange={(e) => setFrom(e.target.value)} style={{ width: 'auto', padding: '6px 8px' }} />
        <span className="muted">–</span>
        <input type="time" aria-label="Closes" value={to} onChange={(e) => setTo(e.target.value)} style={{ width: 'auto', padding: '6px 8px' }} />
      </div>
      <div className="row" style={{ marginTop: 8, flexWrap: 'wrap', gap: 6 }}>
        <button type="button" disabled={busy || !from} onClick={save}>Save</button>
        {hasGame ? (
          <>
            <button type="button" className="secondary" disabled={busy || court.closing_after_game}
              onClick={() => act('close_court', { p_session: sessionId, p_court: court.court_no, p_when: 'after_game' })}>Close after this game</button>
            <button type="button" className="secondary" disabled={busy}
              onClick={() => act('close_court', { p_session: sessionId, p_court: court.court_no, p_when: 'now' })}>Close now (cancels the game)</button>
          </>
        ) : (
          <button type="button" className="secondary" disabled={busy}
            onClick={() => act('close_court', { p_session: sessionId, p_court: court.court_no, p_when: 'now' })}>Close now</button>
        )}
      </div>
    </div>
  )
}

function GameRow({ game, nameOf, busy, act, now }: {
  game: CourtGame
  nameOf: (id: number) => string
  busy: boolean
  act: Act
  now: number
}) {
  const [a, setA] = useState('')
  const [b, setB] = useState('')
  const side = (n: number) =>
    game.game_players.filter((gp) => gp.side === n && !gp.left_at).sort((x, y) => x.slot - y.slot).map((gp) => nameOf(gp.player_id)).join(' & ')
  const sets = a !== '' && b !== '' ? [[Number(a), Number(b)]] : null

  return (
    <div style={{ marginTop: 6 }}>
      <p style={{ margin: '0 0 6px' }}>
        {side(1)} <span className="muted">vs</span> {side(2)} <span className="muted">· {minutesSince(game.started_at, now)} min</span>
      </p>
      <div className="row score-row">
        <input type="number" min={0} max={99} inputMode="numeric" aria-label="Score, first side" placeholder="–" value={a} onChange={(e) => setA(e.target.value)} />
        <input type="number" min={0} max={99} inputMode="numeric" aria-label="Score, second side" placeholder="–" value={b} onChange={(e) => setB(e.target.value)} />
        <button type="button" disabled={busy} onClick={() => act('finish_game', { p_game: game.id, p_sets: sets })}>Game finished</button>
        <button type="button" className="link" disabled={busy} onClick={() => act('void_game', { p_game: game.id })}>Cancel</button>
      </div>
    </div>
  )
}
