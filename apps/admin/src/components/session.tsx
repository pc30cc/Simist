'use client'

import { createContext, useCallback, useContext, useEffect, useRef, useState } from 'react'
import { usePathname, useRouter } from 'next/navigation'
import { api, ApiError, setAuthLostHandler, setCsrfToken, setReauthHandler } from '@/lib/api'
import { areaOf, loginPath } from '@/lib/area'
import { useI18n } from './providers'
import { Modal, TextField, errorText } from './ui'

export interface SessionUser {
  id: string
  email: string
  display_name: string
  role: string
  reseller_id: string | null
  locale: 'fa' | 'en'
  mfa_enabled: boolean
}

export interface Session {
  state: 'ACTIVE' | 'MFA_PENDING' | 'MFA_ENROLL'
  csrf_token: string
  user: SessionUser
  permissions: string[]
  reauth_until: string | null
  branding: { app_name: string; public_domain: string; support_email: string }
}

interface Ctx {
  session: Session
  can: (perm: string) => boolean
  refresh: () => Promise<void>
}

const SessionCtx = createContext<Ctx | null>(null)

export function useSession(): Ctx {
  const v = useContext(SessionCtx)
  if (!v) throw new Error('useSession outside SessionProvider')
  return v
}

/** Loads the session for panel pages; sends people without a full session to their panel's sign-in. */
export function SessionProvider({ children }: { children: React.ReactNode }) {
  const router = useRouter()
  const path = usePathname()
  const { setBranding } = useI18n()
  const [session, setSession] = useState<Session | null>(null)
  const pathRef = useRef(path)
  useEffect(() => {
    pathRef.current = path
  }, [path])

  const toLogin = useCallback(() => {
    const area = areaOf(pathRef.current)
    router.replace(`${loginPath(area)}?next=${encodeURIComponent(pathRef.current || `/${area}`)}`)
  }, [router])

  const apply = useCallback(
    (s: Session) => {
      if (s.state !== 'ACTIVE') return toLogin()
      setCsrfToken(s.csrf_token)
      setSession(s)
      setBranding(s.branding)
    },
    [toLogin, setBranding],
  )

  const refresh = useCallback(async () => {
    try {
      apply(await api<Session>('GET', '/v1/auth/session'))
    } catch {
      toLogin()
    }
  }, [apply, toLogin])

  useEffect(() => {
    let live = true
    api<Session>('GET', '/v1/auth/session').then(
      (s) => live && apply(s),
      () => live && toLogin(),
    )
    setAuthLostHandler(() => toLogin())
    return () => {
      live = false
      setAuthLostHandler(null)
    }
  }, [apply, toLogin])

  if (!session) return null
  const can = (p: string) => session.permissions.includes(p)
  return (
    <SessionCtx.Provider value={{ session, can, refresh }}>
      {children}
      <ReauthDialog user={session.user} />
    </SessionCtx.Provider>
  )
}

/** Registers the global re-authentication prompt used when the API answers reauth_required. */
function ReauthDialog({ user }: { user: SessionUser }) {
  const { t } = useI18n()
  const [open, setOpen] = useState(false)
  const [password, setPassword] = useState('')
  const [code, setCode] = useState('')
  const [err, setErr] = useState('')
  const [busy, setBusy] = useState(false)
  const resolver = useRef<((ok: boolean) => void) | null>(null)

  useEffect(() => {
    setReauthHandler(
      () =>
        new Promise<boolean>((resolve) => {
          resolver.current = resolve
          setPassword('')
          setCode('')
          setErr('')
          setOpen(true)
        }),
    )
    return () => setReauthHandler(null)
  }, [])

  const finish = (ok: boolean) => {
    setOpen(false)
    resolver.current?.(ok)
    resolver.current = null
  }

  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    setBusy(true)
    setErr('')
    try {
      await api('POST', '/v1/auth/reauth', { password, code: code.replace(/\s/g, '') })
      finish(true)
    } catch (e2) {
      setErr(e2 instanceof ApiError ? errorText(e2, t) : t('errors.generic'))
    } finally {
      setBusy(false)
    }
  }

  return (
    <Modal open={open} title={t('auth.reauthTitle')} onClose={() => finish(false)}>
      <form className="form" onSubmit={submit}>
        <p className="muted">{t('auth.reauthIntro')}</p>
        <TextField label={t('auth.password')} type="password" value={password} onChange={setPassword} autoComplete="current-password" required name="reauth-password" />
        {user.mfa_enabled && (
          <TextField label={t('auth.code')} value={code} onChange={setCode} inputMode="numeric" autoComplete="one-time-code" dir="ltr" required name="reauth-code" />
        )}
        {err && (
          <p className="field-error" role="alert">
            {err}
          </p>
        )}
        <div className="row">
          <span className="spacer" />
          <button type="button" className="btn" onClick={() => finish(false)}>
            {t('common.cancel')}
          </button>
          <button type="submit" className="btn btn-primary" disabled={busy}>
            {t('common.confirm')}
          </button>
        </div>
      </form>
    </Modal>
  )
}
