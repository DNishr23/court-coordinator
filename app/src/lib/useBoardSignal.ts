// Calls `onChange` whenever the database says this group's board changed.
// The database sends a tiny "changed" message on the channel board:<join code>
// after every action (see migration 20261205000100). The message holds no data;
// screens re-read what they show. A slow timer covers dropped connections.
import { useEffect, useRef } from 'react'
import { supabase } from './supabase'

const FALLBACK_SECONDS = 30

export function useBoardSignal(joinCode: string, onChange: () => void) {
  const callback = useRef(onChange)
  useEffect(() => {
    callback.current = onChange
  })

  useEffect(() => {
    const channel = supabase
      .channel(`board:${joinCode}`)
      .on('broadcast', { event: 'changed' }, () => callback.current())
      .subscribe()
    const timer = setInterval(() => callback.current(), FALLBACK_SECONDS * 1000)
    const onVisible = () => document.visibilityState === 'visible' && callback.current()
    document.addEventListener('visibilitychange', onVisible)
    return () => {
      supabase.removeChannel(channel)
      clearInterval(timer)
      document.removeEventListener('visibilitychange', onVisible)
    }
  }, [joinCode])
}
