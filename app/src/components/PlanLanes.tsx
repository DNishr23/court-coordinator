// Planned rounds on the players' board as court lanes: one row per court, the game on now
// and the next rounds to the right. Names only, no strength (BR-01).
import { courtName, sideText, type BoardData } from '../lib/board'
import { clock } from '../lib/time'

export function PlanLanes({ board }: { board: BoardData }) {
  const plan = board.plan
  if (!plan) return null
  const venue = board.format.venue_word
  const courts = board.courts
  return (
    <>
      <p className="muted">
        {plan.current_round ? `Round ${plan.current_round}` : 'Round 1 next'}
        {plan.total_rounds ? ` of ${plan.total_rounds}` : ''}
      </p>
      <div className="lanes-scroll">
        <table className="lanes">
          <thead>
            <tr>
              <th />
              <th>Now</th>
              {plan.next.map((r) => <th key={r.round}>Round {r.round} <span className="sub">about {clock(r.start)}</span></th>)}
            </tr>
          </thead>
          <tbody>
            {courts.map((c) => (
              <tr key={c.court}>
                <th scope="row">{courtName(c, venue)}</th>
                <td className={c.sides ? 'on' : 'off'}>{c.sides ? <>{sideText(c.sides[0])} <i>v</i> {sideText(c.sides[1])}</> : <em>free</em>}</td>
                {plan.next.map((r) => {
                  const g = r.games.find((x) => x.court === c.court)
                  return <td key={r.round}>{g ? <>{sideText(g.sides[0])} <i>v</i> {sideText(g.sides[1])}</> : <em>not open</em>}</td>
                })}
              </tr>
            ))}
            <tr className="sitting">
              <th scope="row">Sitting out</th>
              <td />
              {plan.next.map((r) => <td key={r.round}>{(r.sitting ?? []).join(', ') || 'nobody'}</td>)}
            </tr>
          </tbody>
        </table>
      </div>
    </>
  )
}
