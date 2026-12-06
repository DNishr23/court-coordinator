// "Copy to chat" button: reads the board fresh, builds the text and copies it.
// On phones that can share, "Share" opens the share sheet (WhatsApp, Messages...).
// If the clipboard is blocked, the text is shown to select by hand.
import { useState } from 'react'
import { supabase } from '../lib/supabase'
import { chatText } from '../lib/chatText'
import type { BoardData } from '../lib/board'

export function CopyToChat({ code }: { code: string }) {
  const [state, setState] = useState<'idle' | 'copied' | 'error'>('idle')
  const [fallback, setFallback] = useState<string | null>(null)
  const canShare = typeof navigator !== 'undefined' && 'share' in navigator

  async function text() {
    const { data, error } = await supabase.rpc('get_board', { p_join_code: code })
    if (error || !data) throw new Error('board')
    return chatText(data as BoardData)
  }

  async function copy() {
    setFallback(null)
    let t = ''
    try {
      t = await text()
      await navigator.clipboard.writeText(t)
      setState('copied')
      setTimeout(() => setState('idle'), 2000)
    } catch {
      if (t) setFallback(t)
      else setState('error')
    }
  }

  async function share() {
    try {
      await navigator.share({ text: await text() })
    } catch {
      /* closed the share sheet, or sharing isn't allowed: nothing to do */
    }
  }

  return (
    <div>
      <div className="row" style={{ gap: 6 }}>
        <button type="button" className="secondary" onClick={copy}>{state === 'copied' ? 'Copied' : 'Copy to chat'}</button>
        {canShare && <button type="button" className="secondary" onClick={share}>Share</button>}
      </div>
      {state === 'error' && <p className="error">Couldn't read the board. Try again.</p>}
      {fallback && (
        <textarea readOnly value={fallback} rows={8} style={{ marginTop: 8, width: '100%' }}
          onFocus={(e) => e.currentTarget.select()} aria-label="Text to copy" />
      )}
    </div>
  )
}
