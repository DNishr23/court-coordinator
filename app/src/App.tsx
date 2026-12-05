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
      <main>
        <h1>Court Coordinator</h1>
        <Board code={boardCode} />
      </main>
    )
  }
  return <StaffApp />
}

function StaffApp() {
  const { session, loading } = useAuth()

  return (
    <main>
      <h1>Court Coordinator</h1>
      {loading && <p className="muted">Loading…</p>}
      {!loading && !session && <SignIn />}
      {/* key: a different person signing in starts with a fresh screen */}
      {session && <StaffHome key={session.user.id} session={session} />}
    </main>
  )
}

function StaffHome({ session }: { session: Session }) {
  const [memberships, setMemberships] = useState<Membership[] | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [version, setVersion] = useState(0)

  // The groups this person helps run. Row-level security returns only their own.
  useEffect(() => {
    let current = true
    supabase
      .from('group_members')
      .select('role, can_unlock_skill, group:groups(id, name, slug, join_code, format_code, owner_id)')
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

  // Signing out relocks skill data first, while the session can still call the database.
  async function signOut() {
    await Promise.all((memberships ?? []).map((m) => supabase.rpc('lock_skill', { p_group: m.group.id })))
    await supabase.auth.signOut()
  }

  return (
    <>
      <div className="spread">
        <p className="muted" style={{ margin: 0 }}>{session.user.email}</p>
        <button type="button" className="link" onClick={signOut}>Sign out</button>
      </div>
      {error && <p className="error">{error}</p>}
      {memberships === null && !error && <p className="muted">Loading…</p>}
      {memberships?.length === 0 && <CreateGroup onCreated={() => setVersion((v) => v + 1)} />}
      {memberships && memberships.length > 0 && <GroupHome membership={memberships[0]} />}
    </>
  )
}
