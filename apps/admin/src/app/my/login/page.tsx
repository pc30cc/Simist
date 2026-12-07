'use client'

import Link from 'next/link'
import { useState } from 'react'
import { useRouter } from 'next/navigation'
import { api, ApiError, setCsrfToken } from '@/lib/api'
import { useI18n } from '@/components/providers'
import { CustomerShell } from '@/components/customer'
import { Notice, TextField, errorText } from '@/components/ui'

export default function CustomerLogin() {
  const { t } = useI18n()
  const router = useRouter()
  const [email, setEmail] = useState('')
  const [password, setPassword] = useState('')
  const [err, setErr] = useState('')
  const [unverified, setUnverified] = useState(false)
  const [note, setNote] = useState('')
  const [busy, setBusy] = useState(false)
  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    setBusy(true)
    setErr('')
    setUnverified(false)
    try {
      const r = await api<{ csrf_token: string }>('POST', '/v1/customer/login', { email: email.trim(), password, client: 'web' })
      setCsrfToken(r.csrf_token)
      router.replace('/my')
    } catch (e2) {
      if (e2 instanceof ApiError && e2.code === 'email_unverified') setUnverified(true)
      else setErr(errorText(e2, t))
    } finally {
      setBusy(false)
    }
  }
  const resend = async () => {
    try {
      await api('POST', '/v1/customer/verify/resend', { email: email.trim() })
    } catch {
      /* the answer is generic either way */
    }
    setNote(t('my.resent'))
  }
  return (
    <CustomerShell>
      <section className="card auth-card">
        <form className="form" onSubmit={submit}>
          <h1>{t('my.login')}</h1>
          <TextField label={t('my.email')} type="email" value={email} onChange={setEmail} autoComplete="username" dir="ltr" required name="email" />
          <TextField label={t('auth.password')} type="password" value={password} onChange={setPassword} autoComplete="current-password" required name="password" />
          {err && <p className="field-error" role="alert">{err}</p>}
          {unverified && (
            <Notice kind="warn">
              {t('my.unverified')}{' '}
              <button type="button" className="btn btn-sm" onClick={resend}>{t('my.resend')}</button>
            </Notice>
          )}
          {note && <Notice>{note}</Notice>}
          <button className="btn btn-primary" disabled={busy}>{t('my.login')}</button>
          <p className="small">
            <Link href="/my/reset">{t('my.forgot')}</Link>
            {' · '}
            {t('my.noAccount')} <Link href="/my/signup">{t('my.signup')}</Link>
          </p>
        </form>
      </section>
      <p className="muted small">{t('my.privacyNote')}</p>
    </CustomerShell>
  )
}
