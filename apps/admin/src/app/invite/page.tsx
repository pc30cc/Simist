'use client'

import Link from 'next/link'
import { useEffect, useState } from 'react'
import { api } from '@/lib/api'
import { useI18n } from '@/components/providers'
import { TextField, errorText, Notice } from '@/components/ui'

// The token is read from the URL fragment (#t=...), which browsers never send to a server, and is removed from the
// address bar at once.
export default function InvitePage() {
  const { t } = useI18n()
  const [token, setToken] = useState('')
  const [info, setInfo] = useState<{ email: string; display_name: string } | null>(null)
  const [invalid, setInvalid] = useState(false)
  const [pw, setPw] = useState('')
  const [pw2, setPw2] = useState('')
  const [err, setErr] = useState('')
  const [ok, setOk] = useState(false)
  const [busy, setBusy] = useState(false)

  useEffect(() => {
    // The fragment exists only in the browser, so it is read after mounting.
    const m = /(?:^#|&)t=([A-Za-z0-9_-]{20,})/.exec(location.hash)
    history.replaceState(null, '', location.pathname)
    const tok = m?.[1]
    const load = tok
      ? api<{ email: string; display_name: string }>('POST', '/v1/auth/invite/info', { token: tok })
      : Promise.reject(new Error('no token'))
    load.then(
      (i) => {
        setToken(tok!)
        setInfo(i)
      },
      () => setInvalid(true),
    )
  }, [])

  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    if (pw !== pw2) return setErr(t('invite.mismatch'))
    setBusy(true)
    setErr('')
    try {
      await api('POST', '/v1/auth/invite/accept', { token, password: pw })
      setOk(true)
    } catch (e2) {
      setErr(errorText(e2, t))
    } finally {
      setBusy(false)
    }
  }

  return (
    <div className="auth-wrap">
      <main className="card auth-card" id="main">
        <h1>{t('invite.title')}</h1>
        {invalid && <Notice kind="danger">{t('invite.invalid')}</Notice>}
        {ok && (
          <>
            <Notice kind="ok">{t('invite.success')}</Notice>
            <Link className="btn btn-primary" href="/admin/login">
              {t('invite.goLogin')}
            </Link>
          </>
        )}
        {info && !ok && (
          <form className="form" onSubmit={submit}>
            <p>{t('invite.intro', { name: info.display_name, email: info.email })}</p>
            <TextField label={t('invite.newPassword')} type="password" value={pw} onChange={setPw} autoComplete="new-password" required name="new-password" />
            <TextField label={t('invite.repeat')} type="password" value={pw2} onChange={setPw2} autoComplete="new-password" required name="new-password-2" />
            {err && <p className="field-error" role="alert">{err}</p>}
            <button className="btn btn-primary" type="submit" disabled={busy || pw.length < 12}>
              {t('invite.submit')}
            </button>
          </form>
        )}
      </main>
    </div>
  )
}
