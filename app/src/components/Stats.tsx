// Stats.
//
// StatsView: what anyone with the link sees (BR-06): sessions, games, attendance, waits,
// partners. From get_stats, which has no skill information; players listed by name,
// never ranked (BR-08).
//
// StaffStats (signed-in screens) adds:
//  - CSV exports for the organizer only (BR-02): games, attendance, player totals.
//  - With the tier code only (BR-03, BR-10): win/loss, win %, partnerships, and the
//    extra CSV columns (match style, wins, losses, win %, and a tier column that is off
//    by default).
import { useEffect, useState } from 'react'
import { supabase } from '../lib/supabase'
import { useSkill } from '../lib/useSkill'
import type { Group, Role } from '../lib/types'
import { download, isoDate, isoTime, toCsv } from '../lib/csv'

type PublicStats = {
  sessions: number
  games: number
  since: string | null
  players: { name: string; guest: boolean; sessions: number; games: number; games_per_session: number; wait_per_session: number; partners: number; last: string }[]
  recent_sessions: { started_at: string; ended_at: string; players: number; games: number; courts: number }[]
}

type SkillStats = {
  players: { player_id: number; name: string; scored: number; wins: number; losses: number; win_pct: number | null }[]
  partnerships: { a: string; b: string; games: number; wins: number; win_pct: number }[]
  session_styles: { session_id: number; mode: 'bal' | 'comp' }[]
}

const day = (iso: string) => new Date(iso).toLocaleDateString([], { weekday: 'short', day: 'numeric', month: 'short' })

export function StatsView({ code }: { code: string }) {
  const [stats, setStats] = useState<PublicStats | null>(null)
  const [error, setError] = useState(false)
  const [all, setAll] = useState(false)

  useEffect(() => {
    supabase.rpc('get_stats', { p_join_code: code }).then(({ data, error }) => {
      if (error) setError(true)
      else setStats(data as PublicStats)
    })
  }, [code])

  if (error) return <p className="error">Stats aren't available right now.</p>
  if (!stats) return <p className="muted">Loading stats…</p>
  if (stats.sessions === 0) return <p className="muted">Stats appear after the first session ends.</p>

  const regulars = stats.players.filter((p) => all || !p.guest)
  return (
    <>
      <p className="muted">
        {stats.sessions} session{stats.sessions === 1 ? '' : 's'} · {stats.games} games
        {stats.since && <> · since {day(stats.since)}</>}
      </p>
      <div className="table-wrap">
        <table className="table">
          <thead>
            <tr><th>Player</th><th>Sessions</th><th>Games</th><th>Per session</th><th>Wait / session</th><th>Partners</th></tr>
          </thead>
          <tbody>
            {regulars.map((p) => (
              <tr key={p.name}>
                <td>{p.name}{p.guest && <span className="muted"> (guest)</span>}</td>
                <td>{p.sessions}</td>
                <td>{p.games}</td>
                <td>{p.games_per_session}</td>
                <td>{p.wait_per_session} min</td>
                <td>{p.partners}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {stats.players.some((p) => p.guest) && (
        <button type="button" className="link" style={{ paddingLeft: 0 }} onClick={() => setAll((v) => !v)}>
          {all ? 'Hide guests' : 'Show guests'}
        </button>
      )}
      <div className="label">Recent sessions</div>
      <ul className="list">
        {stats.recent_sessions.map((s) => (
          <li key={s.started_at}>
            <span>{day(s.started_at)} <span className="muted">{isoTime(s.started_at)}–{isoTime(s.ended_at)}</span></span>
            <span className="muted">{s.players} players · {s.games} games</span>
          </li>
        ))}
      </ul>
    </>
  )
}

// The players' board: stats behind a button so the live courts stay on top.
export function BoardStats({ code }: { code: string }) {
  const [open, setOpen] = useState(false)
  return (
    <section className="card">
      <div className="spread">
        <h2>Stats</h2>
        <button type="button" className="link" onClick={() => setOpen((o) => !o)}>{open ? 'Hide' : 'Show'}</button>
      </div>
      {open && <StatsView code={code} />}
    </section>
  )
}

export function StaffStats({ group, role, startOpen = false }: { group: Group; role: Role; startOpen?: boolean }) {
  const skill = useSkill()
  const [open, setOpen] = useState(startOpen)
  return (
    <section className="card">
      <div className="spread">
        <h2>Stats</h2>
        <button type="button" className="link" onClick={() => setOpen((o) => !o)}>{open ? 'Hide' : 'Show'}</button>
      </div>
      {open && (
        <>
          <StatsView code={group.join_code} />
          {role === 'admin' && <Exports group={group} />}
          {skill.unlocked && <SkillTables groupId={group.id} />}
        </>
      )}
    </section>
  )
}

function Exports({ group }: { group: Group }) {
  const skill = useSkill()
  const [tierColumn, setTierColumn] = useState(false)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)

  // Skill data for the extra columns: only asked for while the tier code is unlocked.
  async function skillStats(): Promise<SkillStats | null> {
    if (!skill.unlocked) return null
    const { data, error } = await supabase.rpc('get_skill_stats', { p_group: group.id })
    return error ? null : (data as SkillStats)
  }

  async function run(kind: 'games' | 'attendance' | 'players') {
    setBusy(true)
    setError(null)
    const stamp = isoDate(new Date().toISOString())
    try {
      const extra = await skillStats()
      if (kind === 'games') {
        const { data, error } = await supabase.rpc('export_games', { p_group: group.id })
        if (error) throw error
        const style = new Map((extra?.session_styles ?? []).map((s) => [s.session_id, s.mode === 'comp' ? 'Competitive' : 'Balanced']))
        type G = { session_id: number; session_started: string; game_no: number; court: string; started_at: string; ended_at: string; minutes: number; side1: string; side2: string; score: string | null }
        const rows = (data as G[]).map((g) => [
          isoDate(g.session_started), g.game_no, g.court, isoTime(g.started_at), isoTime(g.ended_at), g.minutes, g.side1, g.side2, g.score,
          ...(extra ? [style.get(g.session_id) ?? ''] : []),
        ])
        download(`${group.slug}-games-${stamp}.csv`, toCsv(
          ['date', 'game', 'court', 'start', 'end', 'minutes', 'side_1', 'side_2', 'score', ...(extra ? ['match_style'] : [])], rows))
      } else {
        const { data, error } = await supabase.rpc('export_attendance', { p_group: group.id })
        if (error) throw error
        type A = { session_started: string; player_id: number; player: string; guest: boolean; minutes_present: number; games: number; waited_minutes: number }
        const att = data as A[]
        if (kind === 'attendance') {
          download(`${group.slug}-attendance-${stamp}.csv`, toCsv(
            ['date', 'player', 'guest', 'minutes_present', 'games', 'waited_minutes'],
            att.map((a) => [isoDate(a.session_started), a.player, a.guest ? 'yes' : 'no', a.minutes_present, a.games, a.waited_minutes])))
        } else {
          const totals = new Map<number, { name: string; guest: boolean; sessions: number; games: number; minutes: number; waited: number }>()
          for (const a of att) {
            const t = totals.get(a.player_id) ?? { name: a.player, guest: a.guest, sessions: 0, games: 0, minutes: 0, waited: 0 }
            t.sessions++; t.games += a.games; t.minutes += Number(a.minutes_present); t.waited += Number(a.waited_minutes)
            totals.set(a.player_id, t)
          }
          const wl = new Map((extra?.players ?? []).map((p) => [p.player_id, p]))
          const withTier = extra && tierColumn
          const rows = [...totals.entries()].sort((x, y) => x[1].name.localeCompare(y[1].name)).map(([id, t]) => [
            t.name, t.guest ? 'yes' : 'no', t.sessions, t.games, t.minutes, t.waited,
            ...(extra ? [wl.get(id)?.wins ?? 0, wl.get(id)?.losses ?? 0, wl.get(id)?.win_pct ?? ''] : []),
            ...(withTier ? [skill.tiers[id] ?? '', skill.flex[id] ? 'yes' : 'no'] : []),
          ])
          download(`${group.slug}-players-${stamp}.csv`, toCsv(
            ['player', 'guest', 'sessions', 'games', 'minutes_present', 'waited_minutes',
              ...(extra ? ['wins', 'losses', 'win_pct'] : []), ...(withTier ? ['tier', 'flex'] : [])], rows))
        }
      }
    } catch (e) {
      setError((e as { message?: string }).message ?? 'Export failed.')
    }
    setBusy(false)
  }

  return (
    <>
      <div className="label">Download (CSV)</div>
      <div className="row" style={{ flexWrap: 'wrap', gap: 6 }}>
        <button type="button" className="secondary" disabled={busy} onClick={() => run('games')}>Games</button>
        <button type="button" className="secondary" disabled={busy} onClick={() => run('attendance')}>Attendance</button>
        <button type="button" className="secondary" disabled={busy} onClick={() => run('players')}>Player totals</button>
      </div>
      {skill.unlocked && (
        <label className="check" style={{ marginTop: 8 }}>
          <input type="checkbox" checked={tierColumn} onChange={(e) => setTierColumn(e.target.checked)} />
          Add tier and Flex columns to Player totals
        </label>
      )}
      {error && <p className="error">{error}</p>}
    </>
  )
}

// Win/loss and partnerships: shown only while the tier code is unlocked (BR-03).
function SkillTables({ groupId }: { groupId: string }) {
  const [data, setData] = useState<SkillStats | null>(null)
  useEffect(() => {
    supabase.rpc('get_skill_stats', { p_group: groupId }).then(({ data }) => setData((data as SkillStats) ?? null))
  }, [groupId])
  if (!data) return null
  return (
    <>
      <div className="label">Win / loss <span className="muted">(games with a score)</span></div>
      <div className="table-wrap">
        <table className="table">
          <thead><tr><th>Player</th><th>Played</th><th>Won</th><th>Lost</th><th>Win %</th></tr></thead>
          <tbody>
            {data.players.map((p) => (
              <tr key={p.player_id}><td>{p.name}</td><td>{p.scored}</td><td>{p.wins}</td><td>{p.losses}</td><td>{p.win_pct ?? '–'}</td></tr>
            ))}
          </tbody>
        </table>
      </div>
      {data.partnerships.length > 0 && (
        <>
          <div className="label">Partnerships <span className="muted">(2+ scored games together)</span></div>
          <div className="table-wrap">
            <table className="table">
              <thead><tr><th>Pair</th><th>Games</th><th>Won</th><th>Win %</th></tr></thead>
              <tbody>
                {data.partnerships.map((p) => (
                  <tr key={p.a + '|' + p.b}><td>{p.a} & {p.b}</td><td>{p.games}</td><td>{p.wins}</td><td>{p.win_pct}</td></tr>
                ))}
              </tbody>
            </table>
          </div>
        </>
      )}
    </>
  )
}
