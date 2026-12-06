// CSV files for download. Names are typed by people, so a value starting with = + - @
// is prefixed with ' to stop a spreadsheet treating it as a formula.

type Cell = string | number | boolean | null | undefined

function cell(v: Cell) {
  if (v === null || v === undefined) return ''
  let s = String(v)
  if (typeof v === 'string' && /^[=+\-@\t\r]/.test(s)) s = `'${s}`
  return /[",\n\r]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s
}

export function toCsv(header: string[], rows: Cell[][]) {
  return [header, ...rows].map((r) => r.map(cell).join(',')).join('\r\n') + '\r\n'
}

export function download(filename: string, csv: string) {
  // The byte-order mark helps Excel read names with accents correctly.
  const url = URL.createObjectURL(new Blob(['﻿' + csv], { type: 'text/csv;charset=utf-8' }))
  const a = document.createElement('a')
  a.href = url
  a.download = filename
  document.body.appendChild(a)
  a.click()
  a.remove()
  setTimeout(() => URL.revokeObjectURL(url), 1000)
}

// Local date and time for files: 2026-12-05, 21:35.
const pad = (n: number) => String(n).padStart(2, '0')
export const isoDate = (iso: string) => {
  const d = new Date(iso)
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`
}
export const isoTime = (iso: string | null) => (iso ? new Date(iso).toTimeString().slice(0, 5) : '')
