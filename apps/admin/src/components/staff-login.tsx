'use client'

import { Suspense, useEffect, useState } from 'react'
import { useRouter, useSearchParams } from 'next/navigation'
import QRCode from 'qrcode'
import { api, setCsrfToken } from '@/lib/api'
import { toLatinDigits } from '@/lib/format'
import { useI18n } from '@/components/providers'
import { TextField, errorText, Notice } from '@/components/ui'
import Link from 'next/link'
import { homeFor, safeNext, type Area } from '@/lib/area'

interface SessionView {
  state: 'ACTIVE' | 'MFA_PENDING' | 'MFA_ENROLL'
  csrf_token: string
  permissions: string[]
}

type Step = 'password' | 'code' | 'enroll' | 'recovery'

function LoginInner({ area }: { area: Area }) {
  const { t, branding, locale, setLocale } = useI18n()
  const router = useRouter()
  const params = useSearchParams()
  const [step, setStep] = useState<Step>('password')
  const [email, setEmail] = useState('')
  const [password, setPassword] = useState('')
  const [code, setCode] = useState('')
  const [useRecovery, setUseRecovery] = useState(false)
  const [err, setErr] = useState('')
  const [busy, setBusy] = useState(false)
  const [secret, setSecret] = useState('')
  const [qr, setQr] = useState('')
  const [codes, setCodes] = useState<string[]>([])
  const [perms, setPerms] = useState<string[]>([])

  const done = (p: string[]) => {
    router.replace(safeNext(params.get('next'), area) ?? homeFor(p, area))
  }

  const after = async (s: SessionView) => {
    setCsrfToken(s.csrf_token)
    setPerms(s.permissions)
    setCode('')
    if (s.state === 'ACTIVE') return done(s.permissions)
    if (s.state === 'MFA_PENDING') return setStep('code')
    const r = await api<{ secret: string; otpauth_uri: string }>('POST', '/v1/auth/mfa/setup')
    setSecret(r.secret)
    setQr(await QRCode.toDataURL(r.otpauth_uri, { margin: 1, width: 200 }))
    setStep('enroll')
  }

  // Resume an unfinished sign-in (for example a reload during the code step).
  useEffect(() => {
    api<SessionView>('GET', '/v1/auth/session')
      .then((s) => after(s))
      .catch(() => {})
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])

  const wrap = (fn: () => Promise<void>) => async (e: React.FormEvent) => {
    e.preventDefault()
    setBusy(true)
    setErr('')
    try {
      await fn()
    } catch (e2) {
      setErr(errorText(e2, t))
    } finally {
      setBusy(false)
    }
  }

  const submitPassword = wrap(async () => {
    await after(await api<SessionView>("POST", "/v1/auth/login", { email: email.trim(), password }))
  })
  const submitCode = wrap(async () => {
    const body = useRecovery ? { recovery_code: code.trim() } : { code: toLatinDigits(code).replace(/\s/g, '') }
    await after(await api<SessionView>('POST', '/v1/auth/mfa/verify', body))
  })
  const submitEnroll = wrap(async () => {
    const r = await api<{ session: SessionView; recovery_codes: string[] }>('POST', '/v1/auth/mfa/activate', {
      code: toLatinDigits(code).replace(/\s/g, ''),
    })
    setCsrfToken(r.session.csrf_token)
    setPerms(r.session.permissions)
    setCodes(r.recovery_codes)
    setStep('recovery')
  })

  return (
    <div className="auth-wrap">
      <main className="card auth-card" id="main">
        <div className="row">
          <div className="brand">
            <span className="brand-mark" aria-hidden="true">
              {branding.app_name.slice(0, 1).toUpperCase()}
            </span>
            <span>{area === 'reseller' ? t('common.resellerPanel') : t('common.appPanel')}</span>
          </div>
          <span className="spacer" />
          <button className="btn btn-sm" onClick={() => setLocale(locale === 'fa' ? 'en' : 'fa')}>
            {locale === 'fa' ? 'English' : 'فارسی'}
          </button>
        </div>
        {step === 'password' && (
          <form className="form" onSubmit={submitPassword}>
            <h1>{t('auth.title')}</h1>
            <TextField label={t('auth.email')} type="email" value={email} onChange={setEmail} autoComplete="username" dir="ltr" required name="email" />
            <TextField label={t('auth.password')} type="password" value={password} onChange={setPassword} autoComplete="current-password" required name="password" />
            {err && <p className="field-error" role="alert">{err}</p>}
            <button className="btn btn-primary" type="submit" disabled={busy}>
              {t('auth.signIn')}
            </button>
            <p className="muted small">{t('auth.privacyNote')}</p>
            <p className="small">
              <Link href="/">{t('common.backToSite')}</Link>
            </p>
          </form>
        )}
        {step === 'code' && (
          <form className="form" onSubmit={submitCode}>
            <h1>{t('auth.mfaTitle')}</h1>
            <p className="muted">{t('auth.mfaPrompt')}</p>
            <TextField
              label={useRecovery ? t('auth.recoveryCode') : t('auth.code')}
              value={code}
              onChange={setCode}
              inputMode={useRecovery ? 'text' : 'numeric'}
              autoComplete="one-time-code"
              dir="ltr"
              required
              name="code"
            />
            {err && <p className="field-error" role="alert">{err}</p>}
            <button className="btn btn-primary" type="submit" disabled={busy}>
              {t('auth.verify')}
            </button>
            <button type="button" className="btn btn-sm" onClick={() => setUseRecovery(!useRecovery)}>
              {useRecovery ? t('auth.useCode') : t('auth.useRecovery')}
            </button>
          </form>
        )}
        {step === 'enroll' && (
          <form className="form" onSubmit={submitEnroll}>
            <h1>{t('auth.enrollTitle')}</h1>
            <p>{t('auth.enrollIntro')}</p>
            {/* eslint-disable-next-line @next/next/no-img-element */}
            {qr && <img className="qr" src={qr} alt="QR" />}
            <p className="small">
              {t('auth.secretManual')} <bdi dir="ltr" className="mono">{secret}</bdi>
            </p>
            <TextField label={t('auth.code')} value={code} onChange={setCode} inputMode="numeric" autoComplete="one-time-code" dir="ltr" required name="code" />
            {err && <p className="field-error" role="alert">{err}</p>}
            <button className="btn btn-primary" type="submit" disabled={busy}>
              {t('auth.activate')}
            </button>
          </form>
        )}
        {step === 'recovery' && (
          <div className="form">
            <h1>{t('auth.recoveryTitle')}</h1>
            <Notice kind="warn">{t('auth.recoveryIntro')}</Notice>
            <div className="codes" dir="ltr">
              {codes.map((c) => (
                <code key={c} className="mono">
                  {c}
                </code>
              ))}
            </div>
            <button className="btn btn-primary" onClick={() => done(perms)}>
              {t('auth.recoveryDone')}
            </button>
          </div>
        )}
      </main>
    </div>
  )
}

export function StaffLogin({ area }: { area: Area }) {
  return (
    <Suspense>
      <LoginInner area={area} />
    </Suspense>
  )
}
