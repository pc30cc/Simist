'use client'

import Link from 'next/link'
import { Suspense, useState } from 'react'
import { useSearchParams } from 'next/navigation'
import { api } from '@/lib/api'
import { useI18n } from '@/components/providers'
import { CustomerShell } from '@/components/customer'
import { Notice, TextField, errorText, useLoad } from '@/components/ui'

function SignupInner() {
  const { t, locale } = useI18n()
  const params = useSearchParams()
  const legal = useLoad<{ terms_version: string; privacy_version: string }>('/v1/public/legal')
  const [email, setEmail] = useState('')
  const [pw, setPw] = useState('')
  const [pw2, setPw2] = useState('')
  const [ref, setRef] = useState(() => (params.get('ref') ?? '').toUpperCase().replace(/[^A-Z0-9]/g, '').slice(0, 16))
  const [terms, setTerms] = useState(false)
  const [privacy, setPrivacy] = useState(false)
  const [err, setErr] = useState('')
  const [done, setDone] = useState(false)
  const [busy, setBusy] = useState(false)
  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    if (pw !== pw2) return setErr(t('invite.mismatch'))
    if (!legal.data) return
    setBusy(true)
    setErr('')
    try {
      await api('POST', '/v1/customer/signup', {
        email: email.trim(), password: pw, locale, referral_code: ref, client: 'web',
        accept_terms_version: legal.data.terms_version, accept_privacy_version: legal.data.privacy_version,
      })
      setDone(true)
    } catch (e2) {
      setErr(errorText(e2, t))
    } finally {
      setBusy(false)
    }
  }
  return (
    <CustomerShell>
      <section className="card auth-card">
        <h1>{t('my.signup')}</h1>
        {done ? (
          <Notice kind="ok">{t('my.checkEmail')}</Notice>
        ) : (
          <form className="form" onSubmit={submit}>
            <TextField label={t('my.email')} type="email" value={email} onChange={setEmail} autoComplete="email" dir="ltr" required name="email" />
            <TextField label={t('my.password')} type="password" value={pw} onChange={setPw} autoComplete="new-password" required name="password" />
            <TextField label={t('my.repeat')} type="password" value={pw2} onChange={setPw2} autoComplete="new-password" required name="password2" />
            <TextField label={t('my.referral')} value={ref} onChange={(v) => setRef(v.toUpperCase())} dir="ltr" name="referral" maxLength={16} />
            {legal.data && (
              <>
                <label className="check">
                  <input type="checkbox" name="terms" checked={terms} onChange={(e) => setTerms(e.target.checked)} required />
                  <span>{t('my.acceptTerms', { v: legal.data.terms_version })} <Link href="/terms" target="_blank">{t('legal.terms')}</Link></span>
                </label>
                <label className="check">
                  <input type="checkbox" name="privacy" checked={privacy} onChange={(e) => setPrivacy(e.target.checked)} required />
                  <span>{t('my.acceptPrivacy', { v: legal.data.privacy_version })} <Link href="/privacy" target="_blank">{t('legal.privacy')}</Link></span>
                </label>
              </>
            )}
            {err && <p className="field-error" role="alert">{err}</p>}
            <button className="btn btn-primary" disabled={busy || !terms || !privacy || pw.length < 12}>{t('my.signup')}</button>
            <p className="small">{t('my.haveAccount')} <Link href="/my/login">{t('my.login')}</Link></p>
          </form>
        )}
      </section>
      <p className="muted small">{t('my.privacyNote')}</p>
    </CustomerShell>
  )
}

export default function SignupPage() {
  return (
    <Suspense>
      <SignupInner />
    </Suspense>
  )
}
