// One shared connection to the Supabase project.
// The URL and publishable key come from .env.local (never committed).
// The publishable key is safe in the browser: the database's access rules decide what it can read.
import { createClient } from '@supabase/supabase-js'

const url = import.meta.env.VITE_SUPABASE_URL
const key = import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY

if (!url || !key) {
  throw new Error('Missing VITE_SUPABASE_URL or VITE_SUPABASE_PUBLISHABLE_KEY in app/.env.local')
}

export const supabase = createClient(url, key)