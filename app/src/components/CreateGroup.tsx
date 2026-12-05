// One-time setup: create the group. The database function also makes you its organizer.
import { useEffect, useState, type FormEvent } from 'react'
import { supabase } from '../lib/supabase'
import type { Format } from '../lib/types'

// "Sunday Doubles!" -> "sunday-doubles": the group's short name, letters, numbers and dashes.
function toSlug(name: string) {
  return name.toLowerCase().trim().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 40)
}

export function CreateGroup({ onCreated }: { onCreated: () => void }) {
  const [formats, setFormats] = useState<Format[]>([])
  const [name, setName] = useState('')
  const [format, setFormat] = useState('badminton-doubles')
  const [error, setError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)

  useEffect(() => {
    supabase
      .from('formats')
      .select('code, name, players_per_side, venue_word')
      .eq('active', true)
      .order('name')
      .then(({ data }) => setFormats(data ?? []))
  }, [])

  async function submit(e: FormEvent) {
    e.preventDefault()
    const slug = toSlug(name)
    if (slug.length < 3) {
      setError('Use a name with at least 3 letters or numbers.')
      return
    }
    setBusy(true)
    setError(null)
    const { error } = await supabase.rpc('create_group', { p_name: name.trim(), p_slug: slug, p_format: format })
    setBusy(false)
    if (error) setError(error.code === '23505' ? 'That name is taken. Try another.' : error.message)
    else onCreated()
  }

  return (
    <form className="card" onSubmit={submit}>
      <h2>Create your group</h2>
      <p className="muted">You only do this once. You can add co-organizers later.</p>
      <label htmlFor="gname">Group name</label>
      <input id="gname" required maxLength={80} value={name} onChange={(e) => setName(e.target.value)} placeholder="Sunday Doubles" />
      {name && <p className="muted" style={{ marginTop: 4 }}>Short name: {toSlug(name) || '…'}</p>}
      <label htmlFor="format">Sport</label>
      <select id="format" value={format} onChange={(e) => setFormat(e.target.value)}>
        {formats.map((f) => (
          <option key={f.code} value={f.code}>{f.name}</option>
        ))}
      </select>
      {error && <p className="error" style={{ marginTop: 12 }}>{error}</p>}
      <div style={{ marginTop: 16 }}>
        <button type="submit" disabled={busy || !name.trim()}>{busy ? 'Creating…' : 'Create group'}</button>
      </div>
    </form>
  )
}
