// Who runs the group: organizers and co-organizers, by sign-in email. The owner adds and
// removes people; anyone with access can see the list. With sign-ups turned off, the owner
// first creates the account in Supabase (Authentication > Users), then adds it here.
// The owner can also archive the group to hide it from the group list.
import { useEffect, useState, type FormEvent } from 'react'
import { supabase } from '../lib/supabase'
import { roleLabel, type Role } from '../lib/types'

type Member = { email: string; role: Role; is_owner: boolean; is_me: boolean }

export function People({ groupId, isOwner, archived, onArchiveChanged }: {
  groupId: string
  isOwner: boolean
  archived: boolean
  onArchiveChanged: () => void
}) {
  const [members, setMembers] = useState<Member[]>([])
  const [email, setEmail] = useState('')
  const [role, setRole] = useState<Role>('co_organizer')
  const [error, setError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const [version, setVersion] = useState(0)
  const [confirmArchive, setConfirmArchive] = useState(false)

  useEffect(() => {
    let current = true
    supabase.rpc('list_members', { p_group: groupId }).then(({ data, error }) => {
      if (!current) return
      if (error) setError(error.message)
      else setMembers((data ?? []) as Member[])
    })
    return () => {
      current = false
    }
  }, [groupId, version])

  async function call(fn: string, args: Record<string, unknown>) {
    setBusy(true)
    setError(null)
    const { error } = await supabase.rpc(fn, args)
    setBusy(false)
    if (error) setError(error.message)
    return !error
  }

  async function add(e: FormEvent) {
    e.preventDefault()
    if (await call('set_member', { p_group: groupId, p_email: email.trim(), p_role: role })) {
      setEmail('')
      setVersion((v) => v + 1)
    }
  }

  return (
    <section className="card">
      <h2>People who run the group</h2>
      <ul className="list">
        {members.map((m) => (
          <li key={m.email}>
            <span>
              {m.email}
              <span className="muted"> · {m.is_owner ? 'Owner' : roleLabel[m.role]}{m.is_me ? ' (you)' : ''}</span>
            </span>
            {isOwner && !m.is_owner && (
              <button type="button" className="link" disabled={busy}
                onClick={async () => { if (await call('set_member', { p_group: groupId, p_email: m.email, p_role: null })) setVersion((v) => v + 1) }}>
                Remove
              </button>
            )}
          </li>
        ))}
      </ul>
      {isOwner && (
        <form onSubmit={add} style={{ marginTop: 12 }}>
          <div className="row" style={{ flexWrap: 'wrap' }}>
            <input className="grow" type="email" required placeholder="Their sign-in email" aria-label="Email"
              value={email} onChange={(e) => setEmail(e.target.value)} style={{ minWidth: 180 }} />
            <select aria-label="Role" value={role} onChange={(e) => setRole(e.target.value as Role)} style={{ width: 'auto' }}>
              <option value="co_organizer">{roleLabel.co_organizer}</option>
              <option value="admin">{roleLabel.admin}</option>
            </select>
            <button type="submit" disabled={busy || !email.trim()}>Add</button>
          </div>
          <p className="note" style={{ marginTop: 6 }}>
            Create their account first in Supabase: Authentication → Users → Add user.
            Co-organizers run courts and Players today; organizers also manage the roster.
          </p>
        </form>
      )}
      {error && <p className="error" style={{ marginTop: 8 }}>{error}</p>}
      {isOwner && (
        <div style={{ marginTop: 16 }}>
          {archived ? (
            <button type="button" className="secondary" disabled={busy}
              onClick={async () => { if (await call('set_group_archived', { p_group: groupId, p_archived: false })) onArchiveChanged() }}>
              Bring this group back
            </button>
          ) : confirmArchive ? (
            <div className="row" style={{ flexWrap: 'wrap' }}>
              <span className="grow">Hide this group from the group list? Its history is kept.</span>
              <button type="button" disabled={busy}
                onClick={async () => { if (await call('set_group_archived', { p_group: groupId, p_archived: true })) onArchiveChanged() }}>Archive</button>
              <button type="button" className="secondary" onClick={() => setConfirmArchive(false)}>Cancel</button>
            </div>
          ) : (
            <button type="button" className="link" style={{ paddingLeft: 0 }} onClick={() => setConfirmArchive(true)}>Archive this group</button>
          )}
        </div>
      )}
    </section>
  )
}
