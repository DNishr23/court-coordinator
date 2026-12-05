// Running a session (organizers and co-organizers, BR-07): start and end the session,
// fill courts, finish games with an optional score, and Players today.
//
// Filling a court here uses a simple stand-in: fewest games first, then longest wait,
// with sides mixed by queue order. Step 5 replaces it with the real match engine on the
// server, which also applies the partner rules. Skill data never reaches this screen.
import { useEffect, useState } from 'react'
import { supabase } from '../lib/supabase'
import { useBoardSignal } from '../lib/useBoardSignal'
import type { Format, Group } from '../lib/types'

type Status = 'play' | 'rest1' | 'rest2' | 'break' | 'out'

type TodayPlayer = {
  player_id: number
  status: Status
  leaves_at: string | null
  games_played: number
  carry_bonus: number
  waiting_since: string | null
  player: { name: string; is_guest: boolean }
}

type CourtGame = {
  id: number
  court_no: number
  started_at: string
  game_players: { player_id: number; side: number; slot: number; left_at: string | null }[]
}

type LiveSession = { id: number; court_count: number; started_at: string; planned_end_at: string | null }

type RosterPlayer = { id: number; name: string }

const statusLabel: Record<Status, string> = { play: 'Play', rest1: 'Rest 1', rest2: 'Rest 2', break: 'Break', out: 'Out' }
const capital = (w: string) => w.charAt(0).toUpperCase() + w.slice(1)
const clock = (iso: string) => new Date(iso).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })

// "21:30" today -> ISO time; if that time already passed today, it means tomorrow.
function todayAt(hhmm: string) {
  const [h, m] = hhmm.split(':').map(Number)
  const d = new Date()
  d.setHours(h, m, 0, 0)
  if (d.getTime() < Date.now() - 60 * 60 * 1000) d.setDate(d.getDate() + 1)
  return d.toISOString()
}

export function Today({ group }: { group: Group }) {
  const [format, setFormat] = useState<Format | null>(null)
  const [session, setSession] = useState<LiveSession | null | undefined>(undefined)
  const [players, setPlayers] = useState<TodayPlayer[]>([])
  const [games, setGames] = useState<CourtGame[]>([])
  const [roster, setRoster] = useState<RosterPlayer[]>([])
  const [error, setError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const [version, setVersion] = useState(0)
  const [now, setNow] = useState(() => Date.now())
  const reload = () => setVersion((v) => v + 1)

  useBoardSignal(group.join_code, reload)
  // Clock for timers and "leaving soon"; also refreshed on every re-read.
  useEffect(() => {
    const t = setInterval(() => setNow(Date.now()), 30000)
    return () => clearInterval(t)
  }, [])

  useEffect(() => {
    supabase
      .from('formats')
      .select('code, name, players_per_side, venue_word')
      .eq('code', group.format_code)
      .single()
      .then(({ data }) => setFormat(data))
  }, [group.format_code])

  // Read today's state: the live session, who's here, and the games on court.
  useEffect(() => {
    let current = true
    async function load() {
      const { data: s, error: e1 } = await supabase
        .from('sessions')
        .select('id, court_count, started_at, planned_end_at')
        .eq('group_id', group.id)
        .eq('status', 'live')
        .maybeSingle()
      if (!current) return
      if (e1) return setError(e1.message)
      setSession(s)
      if (!s) {
        setPlayers([])
        setGames([])
        return
      }
      const [sp, g, r] = await Promise.all([
        supabase
          .from('session_players')
          .select('player_id, status, leaves_at, games_played, carry_bonus, waiting_since, player:players(name, is_guest)')
          .eq('session_id', s.id),
        supabase
          .from('games')
          .select('id, court_no, started_at, game_players(player_id, side, slot, left_at)')
          .eq('session_id', s.id)
          .eq('status', 'on_court')
          .order('court_no'),
        supabase.from('players').select('id, name').eq('group_id', group.id).eq('active', true).eq('is_guest', false).order('name'),
      ])
      if (!current) return
      setNow(Date.now())
      const err = sp.error ?? g.error ?? r.error
      if (err) return setError(err.message)
      setPlayers((sp.data ?? []) as unknown as TodayPlayer[])
      setGames((g.data ?? []) as CourtGame[])
      setRoster(r.data ?? [])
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

  if (session === undefined || !format) return <section className="card"><p className="muted">Loading today…</p></section>

  if (!session) return <StartSession group={group} busy={busy} onStart={(end) => act('start_session', { p_group: group.id, p_planned_end_at: end })} error={error} />

  const venue = capital(format.venue_word)
  const nameOf = (id: number) => players.find((p) => p.player_id === id)?.player.name ?? '?'
  const onCourt = new Set(games.flatMap((g) => g.game_players.filter((gp) => !gp.left_at).map((gp) => gp.player_id)))
  const perGame = format.players_per_side * 2

  // Stand-in queue: playing, not on court, not leaving within 10 minutes; fewest games
  // (after carry-over), then longest wait.
  const soon = now + 10 * 60 * 1000
  const queue = players
    .filter((p) => p.status === 'play' && !onCourt.has(p.player_id) && !(p.leaves_at && new Date(p.leaves_at).getTime() < soon))
    .sort((a, b) =>
      a.games_played - a.carry_bonus - (b.games_played - b.carry_bonus) ||
      new Date(a.waiting_since ?? 0).getTime() - new Date(b.waiting_since ?? 0).getTime())

  function fillCourt(court: number) {
    const pick = queue.slice(0, perGame).map((p) => p.player_id)
    // Mix sides by queue order: 1st and 4th vs 2nd and 3rd (for doubles).
    const side1 = pick.filter((_, i) => i % 4 === 0 || i % 4 === 3)
    const side2 = pick.filter((_, i) => i % 4 === 1 || i % 4 === 2)
    act('start_game', { p_session: session!.id, p_court: court, p_side1: side1, p_side2: side2 })
  }

  const courts = Array.from({ length: session.court_count }, (_, i) => i + 1)
  const notHere = roster.filter((r) => !players.some((p) => p.player_id === r.id))

  return (
    <>
      <section className="card">
        <div className="spread">
          <h2>Today</h2>
          <span className="muted">
            Started {clock(session.started_at)}
            {session.planned_end_at && <> · ends {clock(session.planned_end_at)}</>}
          </span>
        </div>
        {error && <p className="error">{error}</p>}
        <ul className="list">
          {courts.map((c) => {
            const game = games.find((g) => g.court_no === c)
            return (
              <li key={c} style={{ display: 'block' }}>
                <div className="spread">
                  <strong>{venue} {c}</strong>
                  {!game && (
                    <button type="button" disabled={busy || queue.length < perGame} onClick={() => fillCourt(c)}>
                      {queue.length < perGame ? `Need ${perGame} waiting` : 'Fill'}
                    </button>
                  )}
                </div>
                {game && <GameRow key={game.id} game={game} nameOf={nameOf} busy={busy} act={act} now={now} />}
              </li>
            )
          })}
        </ul>
      </section>

      <section className="card">
        <h2>Players today</h2>
        <ul className="list">
          {players
            .slice()
            .sort((a, b) => a.player.name.localeCompare(b.player.name))
            .map((p) => (
              <li key={p.player_id} style={{ display: 'block' }}>
                <div className="spread">
                  <span>
                    {p.player.name}
                    {p.player.is_guest && <span className="muted"> (guest)</span>}
                    <span className="muted"> · {p.games_played} games{onCourt.has(p.player_id) ? ' · on ' + format.venue_word : ''}</span>
                  </span>
                </div>
                <div className="row" style={{ flexWrap: 'wrap', marginTop: 6 }}>
                  {(Object.keys(statusLabel) as Status[]).map((s) => (
                    <button
                      key={s}
                      type="button"
                      className={p.status === s ? '' : 'secondary'}
                      style={{ padding: '4px 10px', fontSize: '0.85rem' }}
                      disabled={busy || p.status === s}
                      onClick={() => act('set_player_status', { p_session: session.id, p_player: p.player_id, p_status: s, p_leaves_at: p.leaves_at })}
                    >
                      {statusLabel[s]}
                    </button>
                  ))}
                  <input
                    type="time"
                    aria-label={`${p.player.name} leaves at`}
                    title="Leaves at"
                    style={{ width: 'auto', padding: '4px 8px' }}
                    value={p.leaves_at ? new Date(p.leaves_at).toTimeString().slice(0, 5) : ''}
                    onChange={(e) => act('set_player_status', { p_session: session.id, p_player: p.player_id, p_status: p.status, p_leaves_at: e.target.value ? todayAt(e.target.value) : null })}
                  />
                </div>
              </li>
            ))}
        </ul>
        <AddToToday sessionId={session.id} notHere={notHere} busy={busy} act={act} />
      </section>

      <section className="card">
        <EndSession busy={busy} onEnd={() => act('end_session', { p_session: session.id })} hasGamesOnCourt={games.length > 0} />
      </section>
    </>
  )
}

function StartSession({ group, busy, onStart, error }: { group: Group; busy: boolean; onStart: (end: string | null) => void; error: string | null }) {
  const [end, setEnd] = useState('')
  return (
    <section className="card">
      <h2>Today</h2>
      <p className="muted">No session running. Starting one adds every active player on the roster to today's list.</p>
      <label htmlFor="end">Ends at (optional)</label>
      <input id="end" type="time" value={end} onChange={(e) => setEnd(e.target.value)} style={{ width: 'auto' }} />
      {error && <p className="error" style={{ marginTop: 12 }}>{error}</p>}
      <div style={{ marginTop: 16 }}>
        <button type="button" disabled={busy} onClick={() => onStart(end ? todayAt(end) : null)}>
          Start session for {group.name}
        </button>
      </div>
    </section>
  )
}

function GameRow({ game, nameOf, busy, act, now }: {
  game: CourtGame
  now: number
  nameOf: (id: number) => string
  busy: boolean
  act: (fn: string, args: Record<string, unknown>) => void
}) {
  const [a, setA] = useState('')
  const [b, setB] = useState('')
  const side = (n: number) =>
    game.game_players.filter((gp) => gp.side === n && !gp.left_at).sort((x, y) => x.slot - y.slot).map((gp) => nameOf(gp.player_id)).join(' & ')
  const mins = Math.max(0, Math.floor((now - new Date(game.started_at).getTime()) / 60000))
  const sets = a !== '' && b !== '' ? [[Number(a), Number(b)]] : null

  return (
    <div style={{ marginTop: 6 }}>
      <p style={{ margin: '0 0 6px' }}>
        {side(1)} <span className="muted">vs</span> {side(2)} <span className="muted">· {mins} min</span>
      </p>
      <div className="row">
        <input type="number" min={0} max={99} inputMode="numeric" aria-label="Score, first side" placeholder="–" value={a} onChange={(e) => setA(e.target.value)} style={{ width: 64 }} />
        <input type="number" min={0} max={99} inputMode="numeric" aria-label="Score, second side" placeholder="–" value={b} onChange={(e) => setB(e.target.value)} style={{ width: 64 }} />
        <button type="button" disabled={busy} onClick={() => act('finish_game', { p_game: game.id, p_sets: sets })}>Game finished</button>
        <button type="button" className="link" disabled={busy} onClick={() => act('void_game', { p_game: game.id })}>Cancel</button>
      </div>
    </div>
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
