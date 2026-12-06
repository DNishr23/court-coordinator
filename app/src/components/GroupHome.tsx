// The signed-in home for one group: who you are, the players' link, and the roster.
import { useState } from 'react'
import type { Membership } from '../lib/types'
import { roleLabel } from '../lib/types'
import { Roster } from './Roster'
import { Today } from './Today'
import { SkillProvider } from '../lib/skill'
import { PrivatePanel } from './PrivatePanel'
import { People } from './People'
import { StaffStats } from './Stats'

export function GroupHome({ membership, isOwner, onGroupChanged }: { membership: Membership; isOwner: boolean; onGroupChanged: () => void }) {
  const { group, role } = membership
  const [copied, setCopied] = useState(false)
  // Players open this link with no login. The board itself arrives in step 3.
  const playerLink = `${window.location.origin}/?g=${encodeURIComponent(group.join_code)}`

  async function copy() {
    try {
      await navigator.clipboard.writeText(playerLink)
      setCopied(true)
      setTimeout(() => setCopied(false), 2000)
    } catch {
      /* clipboard blocked: the link is still on screen to select */
    }
  }

  return (
    <SkillProvider groupId={group.id}>
      <section className="card">
        <h2>{group.name}</h2>
        <p className="muted">You're the {roleLabel[role].toLowerCase()}.</p>
        <label>Players' link (no login needed)</label>
        <code className="link">{playerLink}</code>
        <div style={{ marginTop: 8 }}>
          <button type="button" className="secondary" onClick={copy}>{copied ? 'Copied' : 'Copy link'}</button>
        </div>
      </section>
      <Today group={group} />
      <StaffStats group={group} role={role} />
      <Roster groupId={group.id} role={role} />
      <People groupId={group.id} isOwner={isOwner} archived={!!group.archived_at} onArchiveChanged={onGroupChanged} />
      <PrivatePanel />
    </SkillProvider>
  )
}
