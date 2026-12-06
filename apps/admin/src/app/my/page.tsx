'use client'

import { useEffect, useState } from 'react'
import { useRouter } from 'next/navigation'
import { api, setCsrfToken } from '@/lib/api'
import { useI18n, useToast } from '@/components/providers'
import { CustomerShell } from '@/components/customer'
import { Badge, Empty, Loading, Ltr, Notice, TextField, useAction } from '@/components/ui'

interface Me {
  account: { email: string; locale: 'fa' | 'en'; status: string; email_verified: boolean; deletion_due_at: string | null }
  entitled: boolean
  entitlements: { product_sku: string | null; name_fa: string | null; name_en: string | null; source: string; ends_at: string | null }[]
  device_pairs: { gateway_os: string; gateway_app_version: string; companion_os: string; companion_app_version: string; compatibility: string }[]
  purchases: { product_sku: string; amount_minor: number; currency: string; occurred_at: string; refunded: boolean }[]
  sessions: { id: string; kind: string; current: boolean; last_seen_at: string; user_agent: string }[]
}

export default function MyAccount() {
  const { t, locale, date, money, setLocale } = useI18n()
  const toast = useToast()
  const router = useRouter()
  const { busy, run } = useAction()
  const [me, setMe] = useState<Me | null>(null)
  const [grace, setGrace] = useState(14)
  const [n, setN] = useState(0)
  const [newEmail, setNewEmail] = useState('')
  const [emailPw, setEmailPw] = useState('')
  const [curPw, setCurPw] = useState('')
  const [newPw, setNewPw] = useState('')
  const [delPw, setDelPw] = useState('')
  useEffect(() => {
    let live = true
    api<{ csrf_token?: string }>('GET', '/v1/customer/session')
      .then((s) => {
        if (s.csrf_token) setCsrfToken(s.csrf_token)
        return Promise.all([api<Me>('GET', '/v1/customer/me'), api<{ deletion_grace_days: number }>('GET', '/v1/public/legal')])
      })
      .then(([m, l]) => {
        if (!live) return
        setMe(m)
        setGrace(l.deletion_grace_days)
      })
      .catch(() => live && router.replace('/my/login'))
    return () => {
      live = false
    }
  }, [router, n])
  const reload = () => setN((x) => x + 1)
  const out = async (all: boolean) => {
    await run(() => api('POST', all ? '/v1/customer/logout-all' : '/v1/customer/logout'))
    setCsrfToken('')
    router.replace('/my/login')
  }
  if (!me) return <CustomerShell><Loading /></CustomerShell>
  const a = me.account
  return (
    <CustomerShell actions={<button className="btn btn-sm" onClick={() => out(false)}>{t('my.logout')}</button>}>
      <div className="page-head">
        <div>
          <h1>{t('my.title')}</h1>
          <p className="muted"><Ltr>{a.email}</Ltr></p>
        </div>
      </div>
      {a.status === 'DELETION_REQUESTED' && a.deletion_due_at && (
        <Notice kind="warn">
          {t('my.deletionPending', { date: date(a.deletion_due_at, false) })}{' '}
          <button className="btn btn-sm" disabled={busy} onClick={async () => { if (await run(() => api('POST', '/v1/customer/deletion/cancel'), t('my.deletionCancelled'))) reload() }}>
            {t('my.cancelDeletion')}
          </button>
        </Notice>
      )}
      <section className={`card ${me.entitled ? 'plan-ok' : 'plan-none'}`} aria-labelledby="plan-h">
        <h2 id="plan-h">{t('my.plan')}</h2>
        <p>{me.entitled ? <Badge tone="ok">{t('my.entitled')}</Badge> : <Badge>{t('my.notEntitled')}</Badge>}</p>
        {me.entitlements.length > 0 && (
          <ul>
            {me.entitlements.map((e, i) => (
              <li key={i}>
                {(locale === 'fa' ? e.name_fa : e.name_en) ?? t(`accounts.source_${e.source}`)} — {e.ends_at ? t('my.until', { date: date(e.ends_at, false) }) : t('my.forever')}
              </li>
            ))}
          </ul>
        )}
      </section>
      <section className="card" aria-labelledby="pairs-h">
        <h2 id="pairs-h">{t('my.pairs')}</h2>
        <p className="muted small">{t('my.pairsNote')}</p>
        {me.device_pairs.length === 0 ? <Empty /> : (
          <ul>{me.device_pairs.map((p, i) => <li key={i}><Ltr>{p.gateway_os} · {p.gateway_app_version}</Ltr> ↔ <Ltr>{p.companion_os} · {p.companion_app_version}</Ltr> — {t(`pairs.${p.compatibility}`)}</li>)}</ul>
        )}
      </section>
      <section className="card" aria-labelledby="pur-h">
        <h2 id="pur-h">{t('my.purchases')}</h2>
        {me.purchases.length === 0 ? <p className="muted">{t('my.noPurchases')}</p> : (
          <ul>{me.purchases.map((p, i) => <li key={i}><Ltr mono>{p.product_sku}</Ltr> — {money(p.amount_minor, p.currency)} — {date(p.occurred_at, false)} {p.refunded && <Badge tone="warn">{t('my.refunded')}</Badge>}</li>)}</ul>
        )}
      </section>
      <section className="card" aria-labelledby="ses-h">
        <div className="page-head">
          <h2 id="ses-h">{t('my.sessions')}</h2>
          <button className="btn btn-sm btn-danger" onClick={() => out(true)}>{t('my.signOutAll')}</button>
        </div>
        <ul className="stack">
          {me.sessions.map((s) => (
            <li key={s.id} className="row">
              <Badge tone={s.current ? 'accent' : undefined}>{t(`my.kind_${s.kind}`)}</Badge>
              <span className="small">{date(s.last_seen_at)}</span>
              <span className="small muted">{s.user_agent.slice(0, 60)}</span>
              {s.current ? <span className="small">({t('my.thisSession')})</span> : (
                <button className="btn btn-sm" onClick={async () => { if (await run(() => api('POST', `/v1/customer/sessions/${s.id}/revoke`))) reload() }}>{t('my.signOut')}</button>
              )}
            </li>
          ))}
        </ul>
      </section>
      <section className="card stack" aria-labelledby="set-h">
        <h2 id="set-h">{t('my.settings')}</h2>
        <label className="field">
          <span className="field-label">{t('my.language')}</span>
          <select value={a.locale} onChange={async (e) => { const l = e.target.value as 'fa' | 'en'; if (await run(() => api('POST', '/v1/customer/locale', { locale: l }))) { setLocale(l); reload() } }}>
            <option value="fa">فارسی</option>
            <option value="en">English</option>
          </select>
        </label>
        <form className="form" onSubmit={async (e) => { e.preventDefault(); if (await run(() => api('POST', '/v1/customer/email', { new_email: newEmail.trim(), password: emailPw }), t('my.changeEmailSent'))) { setNewEmail(''); setEmailPw('') } }}>
          <h3>{t('my.changeEmail')}</h3>
          <div className="form-row">
            <TextField label={t('my.newEmail')} type="email" value={newEmail} onChange={setNewEmail} dir="ltr" required name="new_email" />
            <TextField label={t('my.currentPassword')} type="password" value={emailPw} onChange={setEmailPw} autoComplete="current-password" required name="email_password" />
          </div>
          <div><button className="btn" disabled={busy}>{t('common.save')}</button></div>
        </form>
        <form className="form" onSubmit={async (e) => { e.preventDefault(); if (await run(() => api('POST', '/v1/customer/password', { current_password: curPw, new_password: newPw }), t('my.passwordChanged'))) { setCurPw(''); setNewPw(''); reload() } }}>
          <h3>{t('my.changePassword')}</h3>
          <div className="form-row">
            <TextField label={t('my.currentPassword')} type="password" value={curPw} onChange={setCurPw} autoComplete="current-password" required name="current_password" />
            <TextField label={t('my.newPassword')} type="password" value={newPw} onChange={setNewPw} autoComplete="new-password" required name="new_password" />
          </div>
          <div><button className="btn" disabled={busy || newPw.length < 12}>{t('common.save')}</button></div>
        </form>
      </section>
      {a.status === 'ACTIVE' && (
        <section className="card stack" aria-labelledby="del-h">
          <h2 id="del-h">{t('my.deleteTitle')}</h2>
          <Notice kind="warn">{t('my.deleteNote', { days: grace })}</Notice>
          <form className="form" onSubmit={async (e) => { e.preventDefault(); if (await run(() => api('POST', '/v1/customer/deletion', { password: delPw }))) { setDelPw(''); toast(t('common.done')); reload() } }}>
            <TextField label={t('my.currentPassword')} type="password" value={delPw} onChange={setDelPw} autoComplete="current-password" required name="delete_password" />
            <div><button className="btn btn-danger" disabled={busy || !delPw}>{t('my.deleteConfirm')}</button></div>
          </form>
        </section>
      )}
      <p className="muted small">{t('my.privacyNote')}</p>
    </CustomerShell>
  )
}
