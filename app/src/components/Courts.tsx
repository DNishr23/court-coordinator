// The courts during a session: who's on, what's opening or closing, and changes on the day
// (add a court, move its times, rename it, close it after the game or straight away).
import { useState } from 'react'
import { clock, hhmm, atTime, minutesUntil, minutesSince } from '../lib/time'
import { CourtTile, type TileState } from './CourtTile'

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
      <div className="tiles">
        {shown.map((c) => {
          const game = games.find((g) => g.court_no === c.court_no)
          const notOpen = new Date(c.opens_at).getTime() > now
          const waitUntil = !game && waits[c.court_no] && new Date(waits[c.court_no]).getTime() > now ? waits[c.court_no] : undefined
          const st: TileState = game ? 'playing' : notOpen ? 'opens' : closed(c) ? 'closed' : waitUntil ? 'waiting' : 'free'
          const sides = game ? [1, 2].map((n) => game.game_players.filter((gp) => gp.side === n && !gp.left_at)
            .sort((x, y) => x.slot - y.slot).map((gp) => nameOf(gp.player_id))) : null
          return (
            <CourtTile key={c.court_no} name={name(c)} state={st} sides={sides}
              meta={game ? `${minutesSince(game.started_at, now)} min${c.closing_after_game ? ' · last game' : ''}`
                : <CourtTag court={c} game={false} notOpen={notOpen} closed={closed(c)} now={now} venue={venue} />}
              note={notOpen ? `Opens ${clock(c.opens_at)} · in ${minutesUntil(c.opens_at, now)} min`
                : closed(c) ? 'Closed'
                : waitUntil ? <>Waiting for the other {venue.toLowerCase()}<br />fills by {clock(waitUntil)}</>
                : 'Free'}>
              {game && <GameRow key={game.id} game={game} nameOf={nameOf} busy={busy} act={act} />}
              {!rounds && !game && !notOpen && !closed(c) && !c.closing_after_game && (
                <div className="tile-actions">
                  <button type="button" className="secondary" disabled={busy || waiting < perGame}
                    onClick={() => act('fill_court', { p_session: sessionId, p_court: c.court_no })}>
                    {waiting < perGame ? `Need ${perGame} waiting` : 'Fill now'}
                  </button>
                </div>
              )}
              {manage && (
                <div className="tile-actions">
                  <button type="button" className="link" style={{ paddingLeft: 0 }}
                    onClick={() => setEditing(editing === c.court_no ? null : c.court_no)}>
                    {editing === c.court_no ? 'Done editing' : 'Edit this ' + venue.toLowerCase()}
                  </button>
                </div>
              )}
              {manage && editing === c.court_no && <EditCourt sessionId={sessionId} court={c} hasGame={!!game} busy={busy} act={act} />}
            </CourtTile>
          )
        })}
      </div>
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

function CourtTag({ court, game, notOpen, closed, now }: { court: SessionCourt; game: boolean; notOpen: boolean; closed: boolean; now: number; venue: string }) {
  if (notOpen) return <span>opens {clock(court.opens_at)}</span>
  if (court.closing_after_game) return <span className="tag">Closes after this game</span>
  if (closed && !game) return null
  if (court.closes_at && minutesUntil(court.closes_at, now) <= 10) return <span className="tag">Closes {clock(court.closes_at)}</span>
  return <span>{clock(court.opens_at)}–{court.closes_at ? clock(court.closes_at) : 'end'}</span>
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

function GameRow({ game, nameOf, busy, act }: {
  game: CourtGame
  nameOf: (id: number) => string
  busy: boolean
  act: Act
}) {
  const [a, setA] = useState('')
  const [b, setB] = useState('')
  const team = (n: number) =>
    game.game_players.filter((gp) => gp.side === n && !gp.left_at).sort((x, y) => x.slot - y.slot).map((gp) => nameOf(gp.player_id)).join(' & ')
  const sets = a !== '' && b !== '' ? [[Number(a), Number(b)]] : null

  return (
    <div className="tile-actions score-row">
      <input type="number" min={0} max={99} inputMode="numeric" aria-label={`Score, ${team(1)}`} placeholder="0" value={a} onChange={(e) => setA(e.target.value)} />
      <span className="muted" aria-hidden="true">–</span>
      <input type="number" min={0} max={99} inputMode="numeric" aria-label={`Score, ${team(2)}`} placeholder="0" value={b} onChange={(e) => setB(e.target.value)} />
      <button type="button" disabled={busy} onClick={() => act('finish_game', { p_game: game.id, p_sets: sets })}>Game finished</button>
      <button type="button" className="link" disabled={busy} onClick={() => act('void_game', { p_game: game.id })}>Cancel</button>
    </div>
  )
}
