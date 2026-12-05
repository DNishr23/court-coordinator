// The group's regular players. Organizers add players and mark them active or not;
// co-organizers can see the list but not change it (BR-07). Guests are added per session later.
import { useEffect, useState, type FormEvent } from 'react'
import { supabase } from '../lib/supabase'
import type { Player, Role } from '../lib/types'
import { useSkill, type Tier } from '../lib/useSkill'

export function Roster({ groupId, role }: { groupId: string; role: Role }) {
  const [players, setPlayers] = useState<Player[]>([])
  const [name, setName] = useState('')
  const [error, setError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const [version, setVersion] = useState(0) // bump to re-read the list after a change
  const canEdit = role === 'admin'
  const skill = useSkill()
  const showSkill = canEdit && skill.unlocked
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

  const [renaming, setRenaming] = useState<number | null>(null)
  const [newName, setNewName] = useState('')

  async function rename(p: Player) {
    const name = newName.trim()
    if (!name || name === p.name) return setRenaming(null)
    const { error } = await supabase.rpc('update_player', { p_player: p.id, p_name: name, p_active: null })
    if (error) setError(error.code === '23505' ? `${name} is already on the roster.` : error.message)
    else {
      setRenaming(null)
      reload()
    }
  }

  async function toggle(p: Player) {
    setError(null)
    const { error } = await supabase.rpc('update_player', { p_player: p.id, p_name: null, p_active: !p.active })
    if (error) setError(error.message)
    else reload()
  }

  const activeCount = players.filter((p) => p.active).length
  const active = players.filter((p) => p.active)
  const count = (t: Tier) => active.filter((p) => (skill.tiers[p.id] ?? 'B') === t).length
  const flexCount = active.filter((p) => skill.flex[p.id]).length

  async function setSkill(p: Player, tier: Tier, isFlex: boolean) {
    setError(await skill.setSkill(p.id, tier, isFlex))
  }

  return (
    <section className="card">
      <div className="spread">
        <h2>Players</h2>
        <span className="muted">{activeCount} active of {players.length}</span>
      </div>
      {showSkill && (
        <p className="muted">A {count('A')} · B {count('B')} · C {count('C')} · Flex {flexCount} <span>(players with no tier count as B)</span></p>
      )}
      {players.length === 0 && <p className="muted">No players yet.</p>}
      <ul className="list">
        {players.map((p) => (
          <li key={p.id} className="roster-row">
            {renaming === p.id ? (
              <form className="name row" style={{ gap: 4 }} onSubmit={(e) => { e.preventDefault(); rename(p) }}>
                <input aria-label={`New name for ${p.name}`} value={newName} maxLength={40} autoFocus
                  onChange={(e) => setNewName(e.target.value)} style={{ padding: '4px 8px' }} />
                <button type="submit" style={{ padding: '4px 10px' }}>Save</button>
                <button type="button" className="link" onClick={() => setRenaming(null)}>Cancel</button>
              </form>
            ) : canEdit ? (
              <button type="button" className={p.active ? 'name plain' : 'name plain inactive'} title="Rename"
                onClick={() => { setRenaming(p.id); setNewName(p.name) }}>{p.name}</button>
            ) : (
              <span className={p.active ? 'name' : 'name inactive'}>{p.name}</span>
            )}
            {showSkill && (
              <span className="chips">
                {(['A', 'B', 'C'] as const).map((t) => (
                  <button key={t} type="button" className={skill.tiers[p.id] === t ? 'chip on' : 'chip'}
                    aria-pressed={skill.tiers[p.id] === t}
                    onClick={() => setSkill(p, t, !!skill.flex[p.id])}>{t}</button>
                ))}
                <button type="button" className={skill.flex[p.id] ? 'chip on' : 'chip'} aria-pressed={!!skill.flex[p.id]}
                  title="Happy to partner anyone"
                  onClick={() => setSkill(p, skill.tiers[p.id] ?? 'B', !skill.flex[p.id])}>Flex</button>
              </span>
            )}
            {canEdit && (
              <button type="button" className="link action" onClick={() => toggle(p)}>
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
