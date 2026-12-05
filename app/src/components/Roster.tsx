// The group's regular players. Organizers add players and mark them active or not;
// co-organizers can see the list but not change it (BR-07). Guests are added per session later.
import { useEffect, useState, type FormEvent } from 'react'
import { supabase } from '../lib/supabase'
import type { Player, Role } from '../lib/types'

export function Roster({ groupId, role }: { groupId: string; role: Role }) {
  const [players, setPlayers] = useState<Player[]>([])
  const [name, setName] = useState('')
  const [error, setError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const [version, setVersion] = useState(0) // bump to re-read the list after a change
  const canEdit = role === 'admin'
  const reload = () => setVersion((v) => v + 1)

  useEffect(() => {
    let current = true // ignore a late answer if the screen moved on
    supabase
      .from('players')
      .select('id, name, active, is_guest')
      .eq('group_id', groupId)
      .eq('is_guest', false)
      .order('name')
      .then(({ data, error }) => {
        if (!current) return
        if (error) setError(error.message)
        else setPlayers(data ?? [])
      })
    return () => {
      current = false
    }
  }, [groupId, version])

  async function add(e: FormEvent) {
    e.preventDefault()
    setBusy(true)
    setError(null)
    const { error } = await supabase.rpc('add_player', { p_group: groupId, p_name: name.trim() })
    setBusy(false)
    if (error) {
      setError(error.code === '23505' ? `${name.trim()} is already on the roster.` : error.message)
      return
    }
    setName('')
    reload()
  }

  async function toggle(p: Player) {
    setError(null)
    const { error } = await supabase.rpc('update_player', { p_player: p.id, p_name: null, p_active: !p.active })
    if (error) setError(error.message)
    else reload()
  }

  const activeCount = players.filter((p) => p.active).length

  return (
    <section className="card">
      <div className="spread">
        <h2>Players</h2>
        <span className="muted">{activeCount} active of {players.length}</span>
      </div>
      {players.length === 0 && <p className="muted">No players yet.</p>}
      <ul className="list">
        {players.map((p) => (
          <li key={p.id}>
            <span className={p.active ? '' : 'inactive'}>{p.name}</span>
            {canEdit && (
              <button type="button" className="link" onClick={() => toggle(p)}>
                {p.active ? 'Set inactive' : 'Set active'}
              </button>
            )}
          </li>
        ))}
      </ul>
      {canEdit && (
        <form className="row" style={{ marginTop: 12 }} onSubmit={add}>
          <input className="grow" aria-label="New player's name" placeholder="Add a player" maxLength={40} value={name} onChange={(e) => setName(e.target.value)} />
          <button type="submit" disabled={busy || !name.trim()}>Add</button>
        </form>
      )}
      {error && <p className="error" style={{ marginTop: 12 }}>{error}</p>}
    </section>
  )
}
