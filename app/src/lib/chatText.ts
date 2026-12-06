// Copy to chat: a plain-text summary of the board for WhatsApp or a group chat.
// Built only from get_board, so it carries no skill information (BR-10): no tiers, no
// match style, no strength, and scores are listed as games, never as rankings.
import { courtName, sideText, type BoardData } from './board'
import { clock, minutesSince } from './time'

const restText = { rest1: 'sits out 1 game', rest2: 'sits out 2 games', break: 'on a break' }

export function chatText(board: BoardData, now = Date.now()) {
  const venue = board.format.venue_word
  const lines: string[] = []
  const when = new Date(now).toLocaleString([], { weekday: 'short', day: 'numeric', month: 'short', hour: 'numeric', minute: '2-digit' })
  lines.push(`${board.group.name} · ${when}`)

  if (!board.session?.live) {
    lines.push('No session running right now.')
  } else {
    for (const c of board.courts) {
      const name = courtName(c, venue)
      if (c.sides) {
        lines.push(`${name} (${minutesSince(c.started_at ?? new Date(now).toISOString(), now)} min): ${sideText(c.sides[0])} vs ${sideText(c.sides[1])}${c.closing ? ' · last game' : ''}`)
      } else if (new Date(c.opens_at).getTime() > now) {
        lines.push(`${name}: opens ${clock(c.opens_at)}`)
      } else if (c.waiting_until) {
        lines.push(`${name}: waiting for the other ${venue}, starts by ${clock(c.waiting_until)}`)
      } else {
        lines.push(`${name}: free`)
      }
    }
    if (board.plan?.next[0]) {
      const r = board.plan.next[0]
      lines.push('')
      lines.push(`Next: round ${r.round}, about ${clock(r.start)}`)
      for (const g of r.games) lines.push(`  ${courtName(g, venue)}: ${sideText(g.sides[0])} vs ${sideText(g.sides[1])}`)
      if (r.sitting?.length) lines.push(`  Sitting out: ${r.sitting.join(', ')}`)
    } else if (board.next_up.length) {
      lines.push('')
      lines.push(`Next up: ${board.next_up.join(', ')}`)
    }
    if (board.resting.length) lines.push(board.resting.map((r) => `${r.name} ${restText[r.status]}`).join(' · '))
    if (board.leaving.length) lines.push(`Leaving: ${board.leaving.map((l) => `${l.name} at ${clock(l.leaves_at)}`).join(', ')}`)
  }

  const scores = board.recent_results.slice(0, 3)
  if (scores.length) {
    lines.push('')
    lines.push('Latest scores')
    for (const r of scores) {
      const sets = (r.sets ?? []).map(([a, b]) => `${a}–${b}`).join(', ')
      lines.push(`  ${sideText(r.sides[0])} ${sets} ${sideText(r.sides[1])}`)
    }
  }
  return lines.join('\n')
}
