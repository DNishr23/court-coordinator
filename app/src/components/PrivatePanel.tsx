// The faint, unlabeled icon at the bottom of the page and what it opens (BR-05).
// No "Tiers" or "Admin" wording until the code has been entered.
import { useState, type FormEvent } from 'react'
import { useSkill } from '../lib/useSkill'

export function PrivatePanel() {
  const skill = useSkill()
  const [open, setOpen] = useState(false)

  return (
    <div style={{ marginTop: 32, textAlign: 'center' }}>
      <button type="button" className="faint" aria-label="More" onClick={() => setOpen((o) => !o)}>·</button>
      {open && (
        <section className="card" style={{ textAlign: 'left' }}>
          {!skill.canUnlock && <p className="muted">Nothing more for this account.</p>}
          {skill.canUnlock && !skill.codeSet && <SetCode onDone={() => setOpen(false)} />}
          {skill.canUnlock && skill.codeSet && !skill.unlocked && <Unlock />}
          {skill.canUnlock && skill.unlocked && <Unlocked onClose={() => setOpen(false)} />}
        </section>
      )}
    </div>
  )
}

function SetCode({ onDone, needCurrent = false }: { onDone: () => void; needCurrent?: boolean }) {
  const { setCode } = useSkill()
  const [current, setCurrent] = useState('')
  const [code, setCodeValue] = useState('')
  const [again, setAgain] = useState('')
  const [error, setError] = useState<string | null>(null)

  async function submit(e: FormEvent) {
    e.preventDefault()
    if (code.length < 6) return setError('Use at least 6 characters.')
    if (code !== again) return setError("The two entries don't match.")
    const err = await setCode(code, needCurrent ? current : undefined)
    if (err) setError(err)
    else onDone()
  }

  return (
    <form onSubmit={submit}>
      <h2>{needCurrent ? 'Change the code' : 'Set a code'}</h2>
      <p className="muted">Use something different from your sign-in password. It's stored only as a one-way hash.</p>
      {needCurrent && (
        <>
          <label htmlFor="cur">Current code</label>
          <input id="cur" type="password" autoComplete="off" value={current} onChange={(e) => setCurrent(e.target.value)} />
        </>
      )}
      <label htmlFor="code">New code</label>
      <input id="code" type="password" autoComplete="new-password" value={code} onChange={(e) => setCodeValue(e.target.value)} />
      <label htmlFor="again">New code again</label>
      <input id="again" type="password" autoComplete="new-password" value={again} onChange={(e) => setAgain(e.target.value)} />
      {error && <p className="error" style={{ marginTop: 12 }}>{error}</p>}
      <div style={{ marginTop: 16 }}><button type="submit">Save code</button></div>
    </form>
  )
}

function Unlock() {
  const { unlock } = useSkill()
  const [code, setCode] = useState('')
  const [wrong, setWrong] = useState(false)

  async function submit(e: FormEvent) {
    e.preventDefault()
    const ok = await unlock(code)
    setCode('')
    setWrong(!ok)
  }

  return (
    <form onSubmit={submit} className="row">
      <input className="grow" type="password" autoComplete="off" aria-label="Code" placeholder="Code" value={code} onChange={(e) => setCode(e.target.value)} />
      <button type="submit" disabled={!code}>Open</button>
      {wrong && <span className="error">Not recognized.</span>}
    </form>
  )
}

function Unlocked({ onClose }: { onClose: () => void }) {
  const skill = useSkill()
  const [changing, setChanging] = useState(false)
  const [error, setError] = useState<string | null>(null)

  if (changing) return <SetCode needCurrent onDone={() => setChanging(false)} />

  return (
    <>
      <div className="spread">
        <h2>Tiers are showing</h2>
        <button type="button" onClick={async () => { await skill.lock(); onClose() }}>Hide tiers</button>
      </div>
      <p className="muted">Tiers and Flex appear on the roster. They lock by themselves after 2 hours or when the app is reopened.</p>
      <label>Match style</label>
      <div className="row">
        {(['bal', 'comp'] as const).map((m) => (
          <button key={m} type="button" className={skill.mode === m ? '' : 'secondary'} disabled={skill.mode === m}
            onClick={async () => setError(await skill.setMode(m))}>
            {m === 'bal' ? 'Balanced' : 'Competitive'}
          </button>
        ))}
      </div>
      {error && <p className="error" style={{ marginTop: 12 }}>{error}</p>}
      <div style={{ marginTop: 16 }}>
        <button type="button" className="link" onClick={() => setChanging(true)}>Change the code</button>
      </div>
    </>
  )
}
