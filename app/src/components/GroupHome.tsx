// The signed-in home for one group, split into tabs so the screen used on court day
// (Today) isn't buried under the roster: Today · Players · Stats · Group.
// Phones: a bar at the bottom, in thumb reach. Wide screens: tabs under the heading.
// The faint "·" for the tier code stays at the bottom of every tab (BR-05).
import { useState } from 'react'
import type { Membership } from '../lib/types'
import { roleLabel } from '../lib/types'
import { Roster } from './Roster'
import { Today } from './Today'
import { SkillProvider } from '../lib/skill'
import { PrivatePanel } from './PrivatePanel'
import { People } from './People'
import { StaffStats } from './Stats'

type Tab = 'today' | 'players' | 'stats' | 'group'
const TABS: { id: Tab; label: string; icon: string }[] = [
  { id: 'today', label: 'Today', icon: '◎' },
  { id: 'players', label: 'Players', icon: '☰' },
  { id: 'stats', label: 'Stats', icon: '▤' },
  { id: 'group', label: 'Group', icon: '⚙' },
]

function readTab(): Tab {
  try {
    const t = localStorage.getItem('cc.tab')
    return TABS.some((x) => x.id === t) ? (t as Tab) : 'today'
  } catch {
    return 'today'
  }
}

export function GroupHome({ membership, isOwner, onGroupChanged }: { membership: Membership; isOwner: boolean; onGroupChanged: () => void }) {
  const { group, role } = membership
  const [tab, setTabState] = useState<Tab>(readTab)
  const [copied, setCopied] = useState(false)
  // Players open this link with no login.
  const playerLink = `${window.location.origin}/?g=${encodeURIComponent(group.join_code)}`

  function setTab(t: Tab) {
    setTabState(t)
    try { localStorage.setItem('cc.tab', t) } catch { /* not remembered */ }
    window.scrollTo({ top: 0 })
  }

  async function copy() {
    try {
      await navigator.clipboard.writeText(playerLink)
      setCopied(true)
      setTimeout(() => setCopied(false), 2000)
    } catch {
      setTab('group') // clipboard blocked: the link is shown there to select
    }
  }

  return (
    <SkillProvider groupId={group.id}>
      <header className="page-head">
        <div>
          <h1>{group.name}</h1>
          <p className="muted" style={{ margin: 0 }}>You're the {roleLabel[role].toLowerCase()}.</p>
        </div>
        <div className="head-actions">
          <button type="button" className="secondary" onClick={copy}>{copied ? 'Link copied' : 'Copy players’ link'}</button>
          <a className="button-link" href={playerLink} target="_blank" rel="noreferrer">Open board</a>
        </div>
      </header>

      <nav className="tabs" aria-label="Sections">
        {TABS.map((t) => (
          <button key={t.id} type="button" className={tab === t.id ? 'tab on' : 'tab'} aria-current={tab === t.id ? 'page' : undefined}
            onClick={() => setTab(t.id)}>
            <span className="tab-icon" aria-hidden="true">{t.icon}</span>{t.label}
          </button>
        ))}
      </nav>

      {tab === 'today' && <Today group={group} />}
      {tab === 'players' && <Roster groupId={group.id} role={role} />}
      {tab === 'stats' && <StaffStats group={group} role={role} startOpen />}
      {tab === 'group' && (
        <>
          <section className="card">
            <h2>Players’ link</h2>
            <p className="muted">Anyone with this link sees the board. No login needed.</p>
            <code className="link">{playerLink}</code>
            <div style={{ marginTop: 8 }}>
              <button type="button" className="secondary" onClick={copy}>{copied ? 'Copied' : 'Copy link'}</button>
            </div>
          </section>
          <People groupId={group.id} isOwner={isOwner} archived={!!group.archived_at} onArchiveChanged={onGroupChanged} />
        </>
      )}
      <PrivatePanel />
    </SkillProvider>
  )
}
