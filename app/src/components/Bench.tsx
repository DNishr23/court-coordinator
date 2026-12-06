// The bench: who's waiting, in queue order (fewest games, then longest wait; never by
// skill, BR-08). The first game's worth of players is highlighted as "next on".
import { clock } from '../lib/time'

const restText = { rest1: 'sits out 1 game', rest2: 'sits out 2 games', break: 'on a break' }

export function Bench({ names, perGame, resting = [], leaving = [], venue }: {
  names: string[]
  perGame: number
  resting?: { name: string; status: 'rest1' | 'rest2' | 'break' }[]
  leaving?: { name: string; leaves_at: string }[]
  venue: string
}) {
  return (
    <div className="bench">
      <div className="bench-head">
        <span className="eyebrow">Next on</span>
        {names.length > perGame && <span className="note">then in this order</span>}
      </div>
      {names.length === 0 ? (
        <p className="muted" style={{ margin: 0 }}>Everyone is on {venue}.</p>
      ) : (
        <ol className="chips">
          {names.map((n, i) => (
            <li key={n} className={i < perGame ? 'chip-name next' : 'chip-name'}>{n}</li>
          ))}
        </ol>
      )}
      {(resting.length > 0 || leaving.length > 0) && (
        <p className="note" style={{ margin: '8px 0 0' }}>
          {[...resting.map((r) => `${r.name} ${restText[r.status]}`),
            ...leaving.map((l) => `${l.name} leaves ${clock(l.leaves_at)}`)].join(' · ')}
        </p>
      )}
    </div>
  )
}
