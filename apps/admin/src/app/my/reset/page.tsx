'use client'

import Link from 'next/link'
import { useEffect, useState } from 'react'
import { api } from '@/lib/api'
import { useI18n } from '@/components/providers'
import { CustomerShell, takeFragmentToken } from '@/components/customer'
import { Notice, TextField, errorText } from '@/components/ui'

export default function ResetPage() {
  const { t } = useI18n()
  const [token, setToken] = useState<string | null>(null)
  const [ready, setReady] = useState(false)
  const [email, setEmail] = useState('')
  const [pw, setPw] = useState('')
  const [pw2, setPw2] = useState('')
  const [msg, setMsg] = useState<{ kind: 'ok' | 'danger'; text: string } | null>(null)
  const [busy, setBusy] = useState(false)
  useEffect(() => {
    // The fragment exists only in the browser, so it is read after mounting.
    Promise.resolve(takeFragmentToken()).then((tok) => {
      setToken(tok)
      setReady(true)
    })
  }, [])
  const start = async (e: React.FormEvent) => {
    e.preventDefault()
    setBusy(true)
    try {
      await api('POST', '/v1/customer/password/reset', { email: email.trim() })
      setMsg({ kind: 'ok', text: t('my.checkEmail') })
    } catch (e2) {
      setMsg({ kind: 'danger', text: errorText(e2, t) })
    } finally {
      setBusy(false)
    }
  }
  const finish = async (e: React.FormEvent) => {
    e.preventDefault()
    if (pw !== pw2) return setMsg({ kind: 'danger', text: t('invite.mismatch') })
    setBusy(true)
    try {
      await api('POST', '/v1/customer/password/reset/finish', { token, password: pw })
      setMsg({ kind: 'ok', text: t('my.resetDone') })
      setToken(null)
    } catch (e2) {
      setMsg({ kind: 'danger', text: errorText(e2, t) })
    } finally {
      setBusy(false)
    }
  }
  return (
    <CustomerShell>
      <section className="card auth-card stack">
        <h1>{t('my.resetTitle')}</h1>
        {msg && <Notice kind={msg.kind}>{msg.text}</Notice>}
        {ready && !token && !msg && (
          <form className="form" onSubmit={start}>
            <TextField label={t('my.email')} type="email" value={email} onChange={setEmail} dir="ltr" required name="email" autoComplete="email" />
            <button className="btn btn-primary" disabled={busy}>{t('my.resetStart')}</button>
          </form>
        )}
        {token && (
          <form className="form" onSubmit={finish}>
            <TextField label={t('my.newPassword')} type="password" value={pw} onChange={setPw} autoComplete="new-password" required name="new-password" />
            <TextField label={t('my.repeat')} type="password" value={pw2} onChange={setPw2} autoComplete="new-password" required name="new-password-2" />
            <button className="btn btn-primary" disabled={busy || pw.length < 12}>{t('common.save')}</button>
          </form>
        )}
        <Link href="/my/login">{t('my.login')}</Link>
      </section>
    </CustomerShell>
  )
}
