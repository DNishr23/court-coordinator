// Step 1 check: can the app reach the database?
// It reads the sport formats, the one table anyone may read.
import { useEffect, useState } from 'react'
import { supabase } from './lib/supabase'

type Format = { code: string; name: string; players_per_side: number }

export default function App() {
  const [formats, setFormats] = useState<Format[]>([])
  const [error, setError] = useState<string | null>(null)

  useEffect(() => {
    supabase
      .from('formats')
      .select('code, name, players_per_side')
      .order('name')
      .then(({ data, error }) => {
        if (error) setError(error.message)
        else setFormats(data ?? [])
      })
  }, [])

  return (
    <main style={{ fontFamily: 'system-ui, sans-serif', maxWidth: 480, margin: '40px auto', padding: '0 16px' }}>
      <h1>Court Coordinator</h1>
      {error && <p style={{ color: 'crimson' }}>Not connected: {error}</p>}
      {!error && formats.length === 0 && <p>Connecting…</p>}
      {formats.length > 0 && (
        <>
          <p>Connected to Supabase: {formats.length} sport formats.</p>
          <ul>
            {formats.map((f) => (
              <li key={f.code}>
                {f.name} ({f.players_per_side} per side)
              </li>
            ))}
          </ul>
        </>
      )}
    </main>
  )
}