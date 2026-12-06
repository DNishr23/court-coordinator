// Running a session (organizers and co-organizers, BR-07): start and end the session,
// courts with their own times, finishing games, and Players today.
//
// Courts are filled by the database's match engine (fill_open_courts / fill_court), so
// tiers and Flex never reach this screen or this phone (BR-07, BR-08).
import { useEffect, useRef, useState, type ReactNode } from 'react'
import { supabase } from '../lib/supabase'
import { useBoardSignal } from '../lib/useBoardSignal'
import type { Format, Group } from '../lib/types'
import { atTime, clock, hhmm } from '../lib/time'
import { StartSession, WaitChoice } from './StartSession'
import { CopyToChat } from './CopyToChat'
import { Courts, type CourtGame, type SessionCourt } from './Courts'
import { RoundsPanel } from './RoundsPanel'

type Status = 'play' | 'rest1' | 'rest2' | 'break' | 'out'

type TodayPlayer = {
  player_id: number
  status: Status
  leaves_at: string | null
  games_played: number
  player: { name: string; is_guest: boolean }
}

type LiveSession = {
  id: number
  started_at: string
  planned_end_at: string | null
  auto_fill: boolean
  plan_mode: 'live' | 'rounds'
  round_minutes: number
  wait_minutes: number
}

type RosterPlayer = { id: number; name: string }

type FinishedGame = { id: number; court_no: number; ended_at: string }

const statusLabel: Record<Status, string> = { play: 'Play', rest1: 'Rest 1', rest2: 'Rest 2', break: 'Break', out: 'Out' }
const capital = (w: string) => w.charAt(0).toUpperCase() + w.slice(1)

export function Today({ group }: { group: Group }) {
  const [format, setFormat] = useState<Format | null>(null)
  const [session, setSession] = useState<LiveSession | null | undefined>(undefined)
  const [courts, setCourts] = useState<SessionCourt[]>([])
  const [players, setPlayers] = useState<TodayPlayer[]>([])
  const [games, setGames] = useState<CourtGame[]>([])
  const [roster, setRoster] = useState<RosterPlayer[]>([])
  const [lastFinished, setLastFinished] = useState<FinishedGame | null>(null)
  const [waits, setWaits] = useState<Record<number, string>>({})
  const [error, setError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const [version, setVersion] = useState(0)
  const [now, setNow] = useState(() => Date.now())
  const reload = () => setVersion((v) => v + 1)

  useBoardSignal(group.join_code, reload)
  // Clock for timers, opening/closing times and "leaving soon".
  useEffect(() => {
    const t = setInterval(() => setNow(Date.now()), 20000)
    return () => clearInterval(t)
  }, [])
  // When a court's wait runs out, check straight away rather than at the next tick.
  useEffect(() => {
    const times = Object.values(waits).map((w) => new Date(w).getTime() - Date.now()).filter((ms) => ms > 0)
    if (!times.length) return
    const t = setTimeout(() => setNow(Date.now()), Math.min(...times) + 1500)
    return () => clearTimeout(t)
  }, [waits])

  useEffect(() => {
    supabase
      .from('formats')
      .select('code, name, players_per_side, venue_word')
      .eq('code', group.format_code)
      .single()
      .then(({ data }) => setFormat(data))
  }, [group.format_code])

  // Read today's state: the live session, its courts, who's here, and the games on court.
  useEffect(() => {
    let current = true
    async function load() {
      const { data: s, error: e1 } = await supabase
        .from('sessions')
        .select('id, started_at, planned_end_at, auto_fill, plan_mode, round_minutes, wait_minutes')
        .eq('group_id', group.id)
        .eq('status', 'live')
        .maybeSingle()
      if (!current) return
      if (e1) return setError(e1.message)
      setSession(s)
      if (!s) {
        setPlayers([])
        setGames([])
        setCourts([])
        return
      }
      const [c, sp, g, r, f, w] = await Promise.all([
        supabase.from('session_courts').select('court_no, label, opens_at, closes_at, closing_after_game').eq('session_id', s.id).order('court_no'),
        supabase
          .from('session_players')
          .select('player_id, status, leaves_at, games_played, player:players(name, is_guest)')
          .eq('session_id', s.id),
        supabase
          .from('games')
          .select('id, court_no, started_at, game_players(player_id, side, slot, left_at)')
          .eq('session_id', s.id)
          .eq('status', 'on_court')
          .order('court_no'),
        supabase.from('players').select('id, name').eq('group_id', group.id).eq('active', true).eq('is_guest', false).order('name'),
        supabase.from('games').select('id, court_no, ended_at').eq('session_id', s.id).eq('status', 'finished')
          .order('ended_at', { ascending: false }).limit(1).maybeSingle(),
        s.wait_minutes > 0 && s.plan_mode === 'live'
          ? supabase.rpc('court_waits', { p_session: s.id })
          : Promise.resolve({ data: [] as { court_no: number; wait_until: string }[] }),
      ])
      if (!current) return
      setNow(Date.now())
      const err = c.error ?? sp.error ?? g.error ?? r.error
      if (err) return setError(err.message)
      setCourts(c.data ?? [])
      setPlayers((sp.data ?? []) as unknown as TodayPlayer[])
      setGames((g.data ?? []) as CourtGame[])
      setRoster(r.data ?? [])
      setLastFinished(f.data ?? null)
      setWaits(Object.fromEntries(((w.data ?? []) as { court_no: number; wait_until: string }[]).map((x) => [x.court_no, x.wait_until])))
    }
    load()
    return () => {
      current = false
    }
  }, [group.id, version])

  // Run a database function, show its message if it refuses, then re-read.
  async function act(fn: string, args: Record<string, unknown>) {
    setBusy(true)
    setError(null)
    const { error } = await supabase.rpc(fn, args)
    setBusy(false)
    if (error) setError(error.message)
    reload()
  }

  const onCourt = new Set(games.flatMap((g) => g.game_players.filter((gp) => !gp.left_at).map((gp) => gp.player_id)))
  const soon = now + 10 * 60 * 1000
  const waiting = players.filter(
    (p) => p.status === 'play' && !onCourt.has(p.player_id) && !(p.leaves_at && new Date(p.leaves_at).getTime() < soon),
  ).length
  const perGame = (format?.players_per_side ?? 2) * 2

  // When a court opens on schedule, fill it. The database decides whether there's a court
  // ready and enough time; asking when nothing is ready simply starts no game.
  const lastAsk = useRef(0)
  useEffect(() => {
    if (!session?.auto_fill || busy || waiting < perGame) return
    // A court waiting for the other court counts as ready once its wait has run out.
    const ready = courts.some((c) =>
      new Date(c.opens_at).getTime() <= now && !c.closing_after_game &&
      (!c.closes_at || new Date(c.closes_at).getTime() > now) && !games.some((g) => g.court_no === c.court_no) &&
      !(waits[c.court_no] && new Date(waits[c.court_no]).getTime() > now))
    if (!ready || now - lastAsk.current < 30000) return
    lastAsk.current = now
    supabase.rpc('fill_open_courts', { p_session: session.id }).then(({ data }) => { if (data) reload() })
  }, [now, courts, games, session, waiting, perGame, busy, waits])

  if (session === undefined || !format) return <section className="card"><p className="muted">Loading today…</p></section>

  const venue = capital(format.venue_word)

  if (!session)
    return (
      <StartSession group={group} venue={venue} busy={busy} error={error}
        onStart={async ({ p_planned_end_at, p_courts, autoFill, wait, plan }) => {
          setBusy(true)
          setError(null)
          const { data, error } = await supabase.rpc('start_session', { p_group: group.id, p_planned_end_at, p_courts })
          if (!error && data) {
            if (plan.rounds) {
              const r = await supabase.rpc('set_plan_mode', {
                p_session: data, p_mode: 'rounds', p_round_minutes: plan.minutes, p_auto_extend: plan.autoExtend,
              })
              if (r.error) setError(r.error.message)
            } else {
              if (autoFill && wait > 0) await supabase.rpc('set_wait', { p_session: data, p_minutes: wait })
              await supabase.rpc('set_auto_fill', { p_session: data, p_on: autoFill })
            }
          }
          setBusy(false)
          if (error) setError(error.message)
          reload()
        }} />
    )

  const nameOf = (id: number) => players.find((p) => p.player_id === id)?.player.name ?? '?'
  const notHere = roster.filter((r) => !players.some((p) => p.player_id === r.id))

  const live = session.plan_mode === 'live'
  const summary = live
    ? [session.auto_fill ? 'Auto-fill on' : 'Auto-fill off',
       session.auto_fill && courts.length > 1 ? (session.wait_minutes ? `waits up to ${session.wait_minutes} min for the other ${format.venue_word}` : 'refills straight away') : null]
        .filter(Boolean).join(' · ')
    : `Planned rounds · about ${session.round_minutes} min each`

  return (
    <div className="split">
      <div className="split-main">
        <section className="card">
          <div className="spread" style={{ flexWrap: 'wrap', marginBottom: 12 }}>
            <div>
              <h2 style={{ margin: 0 }}>Today</h2>
              <span className="muted">
                {clock(session.started_at)}{session.planned_end_at && <> – {clock(session.planned_end_at)}</>}
              </span>
            </div>
            <CopyToChat code={group.join_code} />
          </div>
          {error && <p className="error">{error}</p>}
          <Courts sessionId={session.id} courts={courts} games={games} venue={venue} nameOf={nameOf}
            waiting={waiting} perGame={perGame} busy={busy} act={act} now={now} rounds={!live} waits={waits} />
          <SessionSettings summary={summary}>
            {live ? (
              <>
                <label className="check">
                  <input type="checkbox" checked={session.auto_fill} disabled={busy}
                    onChange={(e) => act('set_auto_fill', { p_session: session.id, p_on: e.target.checked })} />
                  Fill {format.venue_word}s automatically
                </label>
                {session.auto_fill && courts.length > 1 && (
                  <WaitChoice venue={venue} value={session.wait_minutes} disabled={busy}
                    onChange={(m) => act('set_wait', { p_session: session.id, p_minutes: m })} />
                )}
                <button type="button" className="link" style={{ paddingLeft: 0, marginTop: 6 }} disabled={busy}
                  onClick={() => act('set_plan_mode', { p_session: session.id, p_mode: 'rounds' })}>Switch to planned rounds</button>
              </>
            ) : (
              <p className="note" style={{ margin: 0 }}>Use Switch to live under the plan to go back to live refills.</p>
            )}
          </SessionSettings>
          {!live && (
            <RoundsPanel sessionId={session.id} courts={courts} venue={venue} nameOf={nameOf}
              present={players.filter((p) => p.status !== 'out').map((p) => p.player_id)}
              gamesOnCourt={games.length} busy={busy} act={act} now={now} version={version} />
          )}
          {lastFinished && now - new Date(lastFinished.ended_at).getTime() < 15 * 60 * 1000 && (
            <p className="note" style={{ marginTop: 10 }}>
              Last game finished: {courts.find((c) => c.court_no === lastFinished.court_no)?.label || `${venue} ${lastFinished.court_no}`} at {clock(lastFinished.ended_at)}.{' '}
              <button type="button" className="link" disabled={busy} style={{ padding: 0 }}
                onClick={() => act('undo_finish', { p_game: lastFinished.id })}>Undo</button>
              {' '}(puts that game back on and cancels any game started after it on that {format.venue_word})
            </p>
          )}
        </section>
      </div>

      <div className="split-side">
        <section className="card">
          <div className="spread"><h2>Players today</h2><span className="muted">{players.filter((p) => p.status !== 'out').length} here</span></div>
          <ul className="list">
            {players
              .slice()
              .sort((a, b) => a.player.name.localeCompare(b.player.name))
              .map((p) => {
                const game = games.find((g) => g.game_players.some((gp) => gp.player_id === p.player_id && !gp.left_at))
                return (
                  <TodayRow key={p.player_id} p={p} onCourt={!!game} venue={format.venue_word} busy={busy}
                    sessionStart={session.started_at}
                    swap={game ? <SwapOut gameId={game.id} playerId={p.player_id} busy={busy} act={act} /> : null}
                    onChange={(status, leaves) => act('set_player_status', { p_session: session.id, p_player: p.player_id, p_status: status, p_leaves_at: leaves })} />
                )
              })}
          </ul>
          <p className="note" style={{ marginTop: 6 }}>Number = games today. "Leaves at…" in the list stops new games after that time.</p>
          <AddToToday sessionId={session.id} notHere={notHere} busy={busy} act={act} />
        </section>

        <section className="card">
          <EndSession busy={busy} onEnd={() => act('end_session', { p_session: session.id })} hasGamesOnCourt={games.length > 0} />
        </section>
      </div>
    </div>
  )
}

// Session settings, folded into one line once the session is running.
function SessionSettings({ summary, children }: { summary: string; children: ReactNode }) {
  const [open, setOpen] = useState(false)
  return (
    <div className="settings-line">
      <div className="spread">
        <span className="note">{summary}</span>
        <button type="button" className="link" aria-expanded={open} onClick={() => setOpen((o) => !o)}>{open ? 'Done' : 'Session settings'}</button>
      </div>
      {open && <div className="settings-body">{children}</div>}
    </div>
  )
}

// One player in Players today. The "Leaves at" time box shows only when it's set or being
// set, instead of an empty box on every row.
function TodayRow({ p, onCourt, venue, busy, sessionStart, swap, onChange }: {
  p: TodayPlayer
  onCourt: boolean
  venue: string
  busy: boolean
  sessionStart: string
  swap: ReactNode
  onChange: (status: Status, leaves: string | null) => void
}) {
  const [leaving, setLeaving] = useState(false)
  const showTime = leaving || !!p.leaves_at
  return (
    <li className="today-row">
      <span className="who">
        {p.player.name}
        {p.player.is_guest && <span className="muted"> (guest)</span>}
        <span className="muted"> · {p.games_played}{onCourt ? ' · on ' + venue : ''}</span>
        {swap && <> {swap}</>}
      </span>
      <span className="today-controls">
        {showTime && (
          <>
            <input type="time" aria-label={`${p.player.name} leaves at`} value={hhmm(p.leaves_at)} autoFocus={leaving && !p.leaves_at}
              onChange={(e) => onChange(p.status, e.target.value ? atTime(e.target.value, new Date(sessionStart)) : null)} />
            <button type="button" className="link" aria-label={`Clear leaving time for ${p.player.name}`} disabled={busy}
              onClick={() => { setLeaving(false); if (p.leaves_at) onChange(p.status, null) }}>✕</button>
          </>
        )}
        <select aria-label={`${p.player.name} status`} value={p.status} disabled={busy}
          onChange={(e) => {
            if (e.target.value === 'leave') return setLeaving(true)
            onChange(e.target.value as Status, p.leaves_at)
          }}>
          {(Object.keys(statusLabel) as Status[]).map((st) => <option key={st} value={st}>{statusLabel[st]}</option>)}
          {!showTime && <option value="leave">Leaves at…</option>}
        </select>
      </span>
    </li>
  )
}

// Swap a player off mid-game (BR-09 item 6): the next in line takes their place. Kept here
// in Players today, not on the court cards (organizer instruction, BR-07).
function SwapOut({ gameId, playerId, busy, act }: { gameId: number; playerId: number; busy: boolean; act: (fn: string, args: Record<string, unknown>) => void }) {
  const [open, setOpen] = useState(false)
  if (!open) return <button type="button" className="link" style={{ padding: 0 }} onClick={() => setOpen(true)}>Swap</button>
  return (
    <span className="row swap" style={{ gap: 4, flexWrap: 'wrap', marginTop: 6 }}>
      <button type="button" className="secondary" disabled={busy}
        onClick={() => { act('swap_player', { p_game: gameId, p_out: playerId, p_in: null, p_then: 'out' }); setOpen(false) }}>Leaving today</button>
      <button type="button" className="secondary" disabled={busy}
        onClick={() => { act('swap_player', { p_game: gameId, p_out: playerId, p_in: null, p_then: 'rest1' }); setOpen(false) }}>Sits out next game</button>
      <button type="button" className="link" onClick={() => setOpen(false)}>Cancel</button>
    </span>
  )
}

function AddToToday({ sessionId, notHere, busy, act }: {
  sessionId: number
  notHere: RosterPlayer[]
  busy: boolean
  act: (fn: string, args: Record<string, unknown>) => void
}) {
  const [guest, setGuest] = useState('')
  return (
    <div style={{ marginTop: 12 }}>
      {notHere.length > 0 && (
        <div className="row" style={{ marginBottom: 8 }}>
          <select aria-label="Add a roster player arriving late" defaultValue="" className="grow"
            onChange={(e) => { if (e.target.value) act('join_session', { p_session: sessionId, p_player: Number(e.target.value) }); e.target.value = '' }}>
            <option value="" disabled>Add someone from the roster…</option>
            {notHere.map((r) => <option key={r.id} value={r.id}>{r.name}</option>)}
          </select>
        </div>
      )}
      <form className="row" onSubmit={(e) => { e.preventDefault(); act('add_guest', { p_session: sessionId, p_name: guest.trim() }); setGuest('') }}>
        <input className="grow" placeholder="Guest for today" maxLength={40} value={guest} onChange={(e) => setGuest(e.target.value)} aria-label="Guest's name" />
        <button type="submit" disabled={busy || !guest.trim()}>Add guest</button>
      </form>
    </div>
  )
}

function EndSession({ busy, onEnd, hasGamesOnCourt }: { busy: boolean; onEnd: () => void; hasGamesOnCourt: boolean }) {
  const [confirm, setConfirm] = useState(false)
  if (hasGamesOnCourt) return <p className="muted">Finish or cancel the games on court to end the session.</p>
  return confirm ? (
    <div className="row">
      <span className="grow">End the session and update the week-to-week balance?</span>
      <button type="button" disabled={busy} onClick={onEnd}>End</button>
      <button type="button" className="secondary" onClick={() => setConfirm(false)}>Keep going</button>
    </div>
  ) : (
    <button type="button" className="secondary" onClick={() => setConfirm(true)}>End session</button>
  )
}
