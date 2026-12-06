'use client'

import Link from 'next/link'
import { useState } from 'react'
import { api } from '@/lib/api'
import { useI18n, useToast } from '@/components/providers'
import { useSession } from '@/components/session'
import { Ltr, Notice, TextField, useAction } from '@/components/ui'

export default function MePage() {
  const { t } = useI18n()
  const { session } = useSession()
  const toast = useToast()
  const { busy, run } = useAction()
  const [pw, setPw] = useState('')
  const u = session.user
  return (
    <>
      <div className="page-head"><h1>{t('me.title')}</h1></div>
      <section className="card">
        <dl className="kv">
          <dt>{t('common.name')}</dt><dd>{u.display_name}</dd>
          <dt>{t('common.email')}</dt><dd><Ltr>{u.email}</Ltr></dd>
          <dt>{t('common.role')}</dt><dd>{t(`roles.${u.role}`)}</dd>
        </dl>
        <p>{u.mfa_enabled ? t('me.mfaOn') : t('me.mfaOff')} {!u.mfa_enabled && <Link href="/login">{t('me.setupMfa')}</Link>}</p>
        <Notice>{t('auth.noImpersonation')}</Notice>
      </section>
      <section className="card">
        <form
          className="form"
          onSubmit={async (e) => {
            e.preventDefault()
            if (await run(() => api('POST', '/v1/auth/password', { new_password: pw }), t('me.changed'))) setPw('')
          }}
        >
          <h2>{t('me.changePassword')}</h2>
          <TextField label={t('me.newPassword')} hint={t('invite.newPassword')} type="password" value={pw} onChange={setPw} autoComplete="new-password" required name="new_password" />
          <div><button className="btn btn-primary" disabled={busy || pw.length < 12}>{t('common.save')}</button></div>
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
