'use client'

import { useState } from 'react'
import QRCode from 'qrcode'
import { api, setCsrfToken } from '@/lib/api'
import { toLatinDigits } from '@/lib/format'
import { useI18n, useToast } from '@/components/providers'
import { useSession } from '@/components/session'
import { Ltr, Notice, TextField, useAction } from '@/components/ui'

export function MyAccount() {
  const { t } = useI18n()
  const { session, refresh } = useSession()
  const toast = useToast()
  const { busy, run } = useAction()
  const [pw, setPw] = useState('')
  const [curPw, setCurPw] = useState('')
  const [secret, setSecret] = useState('')
  const [qr, setQr] = useState('')
  const [code, setCode] = useState('')
  const [mfaPw, setMfaPw] = useState('')
  const [codes, setCodes] = useState<string[]>([])
  const u = session.user
  const startSetup = async () => {
    const r = await run(() => api<{ secret: string; otpauth_uri: string }>('POST', '/v1/auth/mfa/setup'))
    if (r) {
      setSecret(r.secret)
      setQr(await QRCode.toDataURL(r.otpauth_uri, { margin: 1, width: 200 }))
    }
  }
  const activate = async (e: React.FormEvent) => {
    e.preventDefault()
    const r = await run(
      () => api<{ session: { csrf_token: string }; recovery_codes: string[] }>('POST', '/v1/auth/mfa/activate', { code: toLatinDigits(code).trim(), current_password: mfaPw }),
      t('me.mfaEnabled'),
    )
    if (r) {
      setCsrfToken(r.session.csrf_token)
      setCodes(r.recovery_codes)
      setSecret('')
      setCode('')
      setMfaPw('')
      refresh()
    }
  }
  return (
    <>
      <div className="page-head"><h1>{t('me.title')}</h1></div>
      <section className="card">
        <dl className="kv">
          <dt>{t('common.name')}</dt><dd>{u.display_name}</dd>
          <dt>{t('common.email')}</dt><dd><Ltr>{u.email}</Ltr></dd>
          <dt>{t('common.role')}</dt><dd>{t(`roles.${u.role}`)}</dd>
        </dl>
        <Notice>{t('auth.noImpersonation')}</Notice>
      </section>
      <section className="card stack" aria-labelledby="mfa-h">
        <h2 id="mfa-h">{t('auth.mfaTitle')}</h2>
        <p>{u.mfa_enabled ? t('me.mfaOn') : t('me.mfaOff')}</p>
        {codes.length > 0 && (
          <>
            <Notice kind="warn">{t('auth.recoveryIntro')}</Notice>
            <div className="codes" dir="ltr">{codes.map((c) => <code key={c} className="mono">{c}</code>)}</div>
          </>
        )}
        {!u.mfa_enabled && !secret && (
          <div><button className="btn btn-primary" disabled={busy} onClick={startSetup}>{t('me.setupMfa')}</button></div>
        )}
        {secret && (
          <form className="form" onSubmit={activate}>
            <p className="muted">{t('me.mfaSetupIntro')}</p>
            {/* eslint-disable-next-line @next/next/no-img-element */}
            {qr && <img className="qr" src={qr} alt="QR" />}
            <p className="small">{t('auth.secretManual')} <bdi dir="ltr" className="mono">{secret}</bdi></p>
            <TextField label={t('my.currentPassword')} type="password" value={mfaPw} onChange={setMfaPw} autoComplete="current-password" required name="mfa_current_password" />
            <TextField label={t('auth.code')} value={code} onChange={setCode} inputMode="numeric" autoComplete="one-time-code" dir="ltr" required name="code" />
            <div><button className="btn btn-primary" disabled={busy || !mfaPw}>{t('auth.activate')}</button></div>
          </form>
        )}
        {u.mfa_enabled && (
          <div>
            <button className="btn btn-danger" disabled={busy} onClick={async () => { if (await run(() => api('POST', '/v1/auth/mfa/disable'), t('me.mfaDisabled'))) refresh() }}>
              {t('me.mfaDisable')}
            </button>
          </div>
        )}
      </section>
      <section className="card">
        <form
          className="form"
          onSubmit={async (e) => {
            e.preventDefault()
            if (await run(() => api('POST', '/v1/auth/password', { current_password: curPw, new_password: pw }), t('me.changed'))) {
              setPw('')
              setCurPw('')
            }
          }}
        >
          <h2>{t('me.changePassword')}</h2>
          <TextField label={t('my.currentPassword')} type="password" value={curPw} onChange={setCurPw} autoComplete="current-password" required name="current_password" />
          <TextField label={t('me.newPassword')} hint={t('invite.newPassword')} type="password" value={pw} onChange={setPw} autoComplete="new-password" required name="new_password" />
          <div><button className="btn btn-primary" disabled={busy || pw.length < 12 || !curPw}>{t('common.save')}</button></div>
        </form>
      </section>
      <section className="card">
        <button
          className="btn"
          disabled={busy}
          onClick={async () => {
            const r = await run(() => api<{ revoked: number }>('POST', '/v1/auth/sessions/revoke-others'))
            if (r) toast(t('me.revoked', { n: r.revoked }))
          }}
        >
          {t('me.revokeOthers')}
        </button>
      </section>
    </>
  )
}
