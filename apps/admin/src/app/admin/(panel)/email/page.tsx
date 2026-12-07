'use client'

import { useState } from 'react'
import { api } from '@/lib/api'
import { useI18n } from '@/components/providers'
import { Guard } from '@/components/shell'
import { Badge, ConfirmWithReason, ErrorBox, Loading, Notice, ReasonField, SelectField, TextField, useAction, useLoad } from '@/components/ui'

interface MailView {
  provider: 'hold' | 'smtp' | 'resend'
  configured: boolean
  from_address: string
  from_name: string
  smtp_host: string
  smtp_port: number
  smtp_user: string
  smtp_tls: string
  smtp_password_set: boolean
  resend_api_key_set: boolean
  secrets_changed_at: string | null
  updated_at: string
  env_mode: string
  effective: string
  effective_from: 'env_hold' | 'panel' | 'env'
  queued: number
  failed: number
  last_failure_class: string | null
}

// Super admin only (D31). Secrets are write-only: the page sends a new value or nothing, and shows set / not set.
export default function EmailSettingsPage() {
  const { t, date, num } = useI18n()
  const { data, error, loading, reload } = useLoad<MailView>('/v1/admin/mail-settings')
  return (
    <Guard perm="settings.write">
      <div className="page-head"><h1>{t('mail.title')}</h1></div>
      {loading && !data && <Loading />}
      {error ? <ErrorBox error={error} onRetry={reload} /> : null}
      {data && (
        <>
          <section className="card" aria-labelledby="st-h">
            <h2 id="st-h">{t('mail.status')}</h2>
            <dl className="kv">
              <dt>{t('mail.effective')}</dt>
              <dd>
                <Badge tone={data.effective === 'hold' ? 'warn' : 'ok'}>{t(`mail.sender_${data.effective}`)}</Badge>{' '}
                <span className="small muted">{t(`mail.from_${data.effective_from}`)}</span>
              </dd>
              <dt>{t('mail.queued')}</dt><dd>{num(data.queued)}</dd>
              <dt>{t('mail.failed')}</dt><dd>{num(data.failed)}{data.last_failure_class && <> · <span className="small">{t(`mail.class_${data.last_failure_class}`)}</span></>}</dd>
            </dl>
            {data.effective_from === 'env_hold' && <Notice kind="warn">{t('mail.envHold')}</Notice>}
          </section>
          <ProviderForm view={data} onDone={reload} />
          <TestMail />
          <p className="muted small">{t('mail.updated', { date: date(data.updated_at) })}</p>
        </>
      )}
    </Guard>
  )
}

function ProviderForm({ view, onDone }: { view: MailView; onDone: () => void }) {
  const { t, date } = useI18n()
  const { busy, run } = useAction()
  const [provider, setProvider] = useState<string>(view.provider)
  const [fromAddress, setFromAddress] = useState(view.from_address)
  const [fromName, setFromName] = useState(view.from_name)
  const [host, setHost] = useState(view.smtp_host)
  const [port, setPort] = useState(String(view.smtp_port))
  const [user, setUser] = useState(view.smtp_user)
  const [tls, setTls] = useState(view.smtp_tls)
  const [password, setPassword] = useState('')
  const [key, setKey] = useState('')
  const [reason, setReason] = useState('')
  const [remove, setRemove] = useState<'smtp_password' | 'resend_api_key' | null>(null)
  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    const body: Record<string, unknown> = { provider, from_address: fromAddress.trim(), from_name: fromName.trim(), smtp_host: host.trim(),
      smtp_port: Number(port) || 587, smtp_user: user.trim(), smtp_tls: tls, reason }
    if (password) body.smtp_password = password
    if (key) body.resend_api_key = key.trim()
    // A secret typed here is sent once and then forgotten by the page.
    const ok = await run(() => api('PUT', '/v1/admin/mail-settings', body), t('mail.saved'))
    setPassword('')
    setKey('')
    if (ok) {
      setReason('')
      onDone()
    }
  }
  const secretState = (set: boolean) => (set ? <Badge tone="ok">{t('mail.set')}</Badge> : <Badge>{t('mail.notSet')}</Badge>)
  return (
    <section className="card" aria-labelledby="pr-h">
      <h2 id="pr-h">{t('mail.provider')}</h2>
      <form className="form" onSubmit={submit} autoComplete="off">
        <SelectField label={t('mail.provider')} value={provider} onChange={setProvider} name="provider"
          options={['hold', 'resend', 'smtp'].map((p) => ({ value: p, label: t(`mail.sender_${p}`) }))} />
        <div className="form-row">
          <TextField label={t('mail.fromAddress')} type="email" value={fromAddress} onChange={setFromAddress} dir="ltr" name="from_address" />
          <TextField label={t('mail.fromName')} value={fromName} onChange={setFromName} maxLength={80} name="from_name" />
        </div>
        {provider === 'resend' && (
          <>
            <p className="row">{t('mail.resendKey')}: {secretState(view.resend_api_key_set)}
              {view.resend_api_key_set && <button type="button" className="btn btn-sm btn-danger" onClick={() => setRemove('resend_api_key')}>{t('mail.remove')}</button>}
            </p>
            <TextField label={view.resend_api_key_set ? t('mail.newKey') : t('mail.resendKey')} type="password" value={key} onChange={setKey}
              dir="ltr" autoComplete="new-password" name="resend_api_key" hint={t('mail.keyHint')} />
          </>
        )}
        {provider === 'smtp' && (
          <>
            <div className="form-row">
              <TextField label={t('mail.smtpHost')} value={host} onChange={setHost} dir="ltr" name="smtp_host" />
              <TextField label={t('mail.smtpPort')} value={port} onChange={setPort} inputMode="numeric" dir="ltr" name="smtp_port" />
            </div>
            <div className="form-row">
              <TextField label={t('mail.smtpUser')} value={user} onChange={setUser} dir="ltr" autoComplete="off" name="smtp_user" />
              <SelectField label={t('mail.smtpTls')} value={tls} onChange={setTls} name="smtp_tls"
                options={[{ value: 'starttls', label: 'STARTTLS' }, { value: 'tls', label: 'TLS (465)' }]} />
            </div>
            <p className="row">{t('mail.smtpPassword')}: {secretState(view.smtp_password_set)}
              {view.smtp_password_set && <button type="button" className="btn btn-sm btn-danger" onClick={() => setRemove('smtp_password')}>{t('mail.remove')}</button>}
            </p>
            <TextField label={view.smtp_password_set ? t('mail.newPassword') : t('mail.smtpPassword')} type="password" value={password}
              onChange={setPassword} dir="ltr" autoComplete="new-password" name="smtp_password" />
          </>
        )}
        {view.secrets_changed_at && <p className="small muted">{t('mail.secretsChanged', { date: date(view.secrets_changed_at) })}</p>}
        <Notice>{t('mail.secretNote')}</Notice>
        <ReasonField value={reason} onChange={setReason} />
        <div><button className="btn btn-primary" disabled={busy || reason.trim().length < 3}>{t('common.save')}</button></div>
      </form>
      <ConfirmWithReason
        open={remove !== null}
        title={remove === 'resend_api_key' ? t('mail.removeKey') : t('mail.removePassword')}
        danger
        onClose={() => setRemove(null)}
        onConfirm={async (r) => {
          if (await run(() => api('POST', '/v1/admin/mail-settings/remove-secret', { secret: remove, reason: r }), t('mail.saved'))) {
            setRemove(null)
            onDone()
          }
        }}
      />
    </section>
  )
}

function TestMail() {
  const { t } = useI18n()
  const { busy, run } = useAction()
  const [to, setTo] = useState('')
  const [result, setResult] = useState<string | null>(null)
  const send = async (e: React.FormEvent) => {
    e.preventDefault()
    setResult(null)
    const r = await run(() => api<{ result: string }>('POST', '/v1/admin/mail-settings/test', { to: to.trim() }))
    if (r) setResult(r.result)
  }
  return (
    <section className="card" aria-labelledby="t-h">
      <h2 id="t-h">{t('mail.test')}</h2>
      <form className="row" onSubmit={send}>
        <TextField label={t('mail.testTo')} type="email" value={to} onChange={setTo} dir="ltr" required name="test_to" />
        <button className="btn" disabled={busy || !to.includes('@')}>{t('mail.sendTest')}</button>
      </form>
      {result && <Notice kind={result === 'sent' ? 'ok' : 'warn'}><span role="status">{t(`mail.class_${result}`)}</span></Notice>}
    </section>
  )
}
