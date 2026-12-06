// One court, drawn like a court: the two sides with a net line between them.
// Used on the players' board and on Today. Shows names, time and state only (BR-01):
// nothing here may hint at skill.
import type { ReactNode } from 'react'

export type TileState = 'playing' | 'free' | 'waiting' | 'opens' | 'closed'

export function CourtTile({ name, state, meta, sides, note, children }: {
  name: string
  state: TileState
  meta?: ReactNode       // timer or time tag, top right
  sides?: string[][] | null
  note?: ReactNode       // shown in place of the sides when nobody is on
  children?: ReactNode   // staff controls (score, Game finished, Fill now, edit)
}) {
  return (
    <div className={`tile ${state}`}>
      <div className="tile-top">
        <strong>{name}</strong>
        {meta && <span className="tile-meta">{meta}</span>}
      </div>
      {sides ? (
        <div className="tile-court">
          <div className="tile-side">{(sides[0] ?? []).join(' & ')}</div>
          <div className="tile-net" role="presentation"><span className="sr-only">versus</span></div>
          <div className="tile-side">{(sides[1] ?? []).join(' & ')}</div>
        </div>
      ) : (
        <div className="tile-empty">{note}</div>
      )}
      {children}
    </div>
  )
}
