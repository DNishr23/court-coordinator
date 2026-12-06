// Decides which screen to show: sign in, create a group, or the group's home.
import { useEffect, useState } from 'react'
import type { Session } from '@supabase/supabase-js'
import { supabase } from './lib/supabase'
import { useAuth } from './lib/useAuth'
import type { Membership } from './lib/types'
import { SignIn } from './components/SignIn'
import { CreateGroup } from './components/CreateGroup'
import { GroupHome } from './components/GroupHome'
import { Board } from './components/Board'

// A link with ?g=<code> is the players' board: no sign-in, read-only.
const boardCode = new URLSearchParams(window.location.search).get('g')

export default function App() {
  if (boardCode) {
    return (
      <main className="wide">
        <Board code={boardCode} />
      </main>
    )
  }
  return <StaffApp />
}

function StaffApp() {
  const { session, loading } = useAuth()

  return (
    <main className="wide">
      {loading && <p className="muted">Loading…</p>}
      {!loading && !session && <><h1>Court Coordinator</h1><SignIn /></>}
      {/* key: a different person signing in starts with a fresh screen */}
      {session && <StaffHome key={session.user.id} session={session} />}
    </main>
  )
}

function StaffHome({ session }: { session: Session }) {
  const [memberships, setMemberships] = useState<Membership[] | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [version, setVersion] = useState(0)
  // Which group is open when you run more than one. Remembered on this device only.
  const [chosen, setChosen] = useState<string | null>(() => {
    try {
      return localStorage.getItem('cc.group')
    } catch {
      return null
    }
  })
  function choose(id: string) {
    setChosen(id)
    try {
      localStorage.setItem('cc.group', id)
    } catch {
      /* private browsing: the choice just isn't remembered */
    }
  }

  // The groups this person helps run. Row-level security returns only their own.
  useEffect(() => {
    let current = true
    supabase
      .from('group_members')
      .select('role, can_unlock_skill, group:groups(id, name, slug, join_code, format_code, owner_id, archived_at)')
      .eq('user_id', session.user.id)
      .then(({ data, error }) => {
        if (!current) return
        if (error) setError(error.message)
        else setMemberships((data ?? []) as unknown as Membership[])
      })
    return () => {
      current = false
    }
  }, [session.user.id, version])

  const [showArchived, setShowArchived] = useState(false)
  // Archived groups (e.g. a practice group) stay out of the list unless asked for.
  const listed = (memberships ?? []).filter((m) => showArchived || !m.group.archived_at)
  const current = listed.find((m) => m.group.id === chosen) ?? listed[0] ?? memberships?.[0]
  const archivedCount = (memberships ?? []).filter((m) => m.group.archived_at).length

  // Signing out relocks skill data first, while the session can still call the database.
  async function signOut() {
    await Promise.all((memberships ?? []).map((m) => supabase.rpc('lock_skill', { p_group: m.group.id })))
    await supabase.auth.signOut()
  }

  return (
    <>
      <div className="topbar">
        <span className="eyebrow">Court Coordinator</span>
        <span className="topbar-right">
          <span className="muted">{session.user.email}</span>
          <button type="button" className="link" onClick={signOut}>Sign out</button>
        </span>
      </div>
      {error && <p className="error">{error}</p>}
      {memberships === null && !error && <p className="muted">Loading…</p>}
      {memberships?.length === 0 && <CreateGroup onCreated={() => setVersion((v) => v + 1)} />}
      {listed.length > 1 && (
        <select aria-label="Group" style={{ marginTop: 12 }} value={current?.group.id}
          onChange={(e) => choose(e.target.value)}>
          {listed.map((m) => (
            <option key={m.group.id} value={m.group.id}>{m.group.name}{m.group.archived_at ? ' (archived)' : ''}</option>
          ))}
        </select>
      )}
      {archivedCount > 0 && (
        <button type="button" className="link" style={{ paddingLeft: 0 }} onClick={() => setShowArchived((v) => !v)}>
          {showArchived ? 'Hide archived groups' : `Show archived groups (${archivedCount})`}
        </button>
      )}
      {current && (
        <GroupHome key={current.group.id} membership={current} isOwner={current.group.owner_id === session.user.id}
          onGroupChanged={() => setVersion((v) => v + 1)} />
      )}
    </>
  )
}
