'use client'

import { useState } from 'react'
import { api } from '@/lib/api'
import { toLatinDigits } from '@/lib/format'
import { useI18n } from '@/components/providers'
import { useSession } from '@/components/session'
import { Guard } from '@/components/shell'
import { Badge, ErrorBox, Loading, Notice, ReasonField, TextField, useAction, useLoad, CurrencySelect } from '@/components/ui'

interface Settings {
  app_name: string
  public_domain: string
  support_email: string
  attribution_window_days: number
  commission_hold_days: number
  commission_rate_bps: number | null
  commission_base: string
  default_currency: string
  require_mfa: boolean
  deletion_grace_days: number
  code_validity_days: number
  terms_version: string
  privacy_version: string
  sources: Record<string, string>
}

export default function SettingsPage() {
  const { data, error, loading, reload } = useLoad<Settings>('/v1/admin/settings')
  if (loading && !data) return <Loading />
  if (error) return <ErrorBox error={error} onRetry={reload} />
  if (!data) return null
  return <SettingsForm key={JSON.stringify(data)} data={data} reload={reload} />
}

function SettingsForm({ data, reload }: { data: Settings; reload: () => void }) {
  const { t, setBranding } = useI18n()
  const { can, refresh } = useSession()
  const { busy, run } = useAction()
  const [reason, setReason] = useState('')
  const [f, setF] = useState<Record<string, string>>(() => ({
        app_name: data.app_name,
        public_domain: data.public_domain,
        support_email: data.support_email,
        attribution_window_days: String(data.attribution_window_days),
        commission_hold_days: String(data.commission_hold_days),
        commission_rate_bps: data.commission_rate_bps === null ? '' : String(data.commission_rate_bps),
        commission_base: data.commission_base,
    default_currency: data.default_currency,
    deletion_grace_days: String(data.deletion_grace_days),
    code_validity_days: String(data.code_validity_days),
    terms_version: data.terms_version,
    privacy_version: data.privacy_version,
  }))
  const [requireMfa, setRequireMfa] = useState(data.require_mfa)
  const write = can('settings.write')
  const set = (k: string) => (v: string) => setF({ ...f, [k]: v })
  const field = (k: string, label: string, opts: { dir?: 'ltr'; numeric?: boolean; hint?: string; multiline?: boolean; placeholder?: string } = {}) => (
    <div>
      <TextField label={label} value={f[k] ?? ''} onChange={set(k)} dir={opts.dir} inputMode={opts.numeric ? 'numeric' : undefined} hint={opts.hint} multiline={opts.multiline} placeholder={opts.placeholder} name={k} />
      <Badge>{t('settings.source')}: {t(`settings.source_${data.sources[k] ?? 'default'}`)}</Badge>
    </div>
  )
  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    const n = (k: string) => Number(toLatinDigits(f[k] ?? ''))
    const body: Record<string, unknown> = { reason }
    if (f.app_name !== data.app_name) body.app_name = f.app_name
    if (f.public_domain !== data.public_domain) body.public_domain = f.public_domain
    if (f.support_email !== data.support_email) body.support_email = f.support_email
    if (n('attribution_window_days') !== data.attribution_window_days) body.attribution_window_days = n('attribution_window_days')
    if (n('commission_hold_days') !== data.commission_hold_days) body.commission_hold_days = n('commission_hold_days')
    const rate = (f.commission_rate_bps ?? '').trim() === '' ? null : n('commission_rate_bps')
    if (rate !== data.commission_rate_bps) body.commission_rate_bps = rate
    if (f.commission_base !== data.commission_base) body.commission_base = f.commission_base
    if (f.default_currency !== data.default_currency) body.default_currency = f.default_currency
    if (requireMfa !== data.require_mfa) body.require_mfa = requireMfa
    if (n('deletion_grace_days') !== data.deletion_grace_days) body.deletion_grace_days = n('deletion_grace_days')
    if (n('code_validity_days') !== data.code_validity_days) body.code_validity_days = n('code_validity_days')
    if (f.terms_version !== data.terms_version) body.terms_version = f.terms_version
    if (f.privacy_version !== data.privacy_version) body.privacy_version = f.privacy_version
    const r = await run(() => api<Settings>('PATCH', '/v1/admin/settings', body), t('settings.saved'))
    if (r) {
      setReason('')
      setBranding({ app_name: r.app_name, public_domain: r.public_domain, support_email: r.support_email })
      reload()
      refresh()
    }
  }
  return (
    <Guard perm="settings.read">
      <div className="page-head"><h1>{t('settings.title')}</h1></div>
      {!write && <Notice>{t('settings.readOnly')}</Notice>}
      <form className="stack" onSubmit={submit}>
        <fieldset className="card form" disabled={!write}>
          <legend><h2>{t('settings.brand')}</h2></legend>
          <Notice>{t('settings.brandNote')}</Notice>
          <div className="form-row">
            {field('app_name', t('settings.appName'))}
            {field('public_domain', t('settings.publicDomain'), { dir: 'ltr' })}
            {field('support_email', t('settings.supportEmail'), { dir: 'ltr' })}
          </div>
        </fieldset>
        <fieldset className="card form" disabled={!write}>
          <legend><h2>{t('settings.business')}</h2></legend>
          <Notice kind="warn">{t('settings.businessNote')}</Notice>
          <div className="form-row">
            {field('attribution_window_days', t('settings.attributionWindow'), { dir: 'ltr', numeric: true })}
            <div>
              <CurrencySelect label={t('settings.currency')} value={f.default_currency ?? 'IRT'} onChange={set('default_currency')} name="default_currency" />
            </div>
          </div>
        </fieldset>
        <fieldset className="card form" disabled={!write}>
          <legend><h2>{t('settings.security')}</h2></legend>
          <Notice kind="warn">{t('settings.requireMfaHint')}</Notice>
          <label className="check">
            <input type="checkbox" name="require_mfa" checked={requireMfa} onChange={(e) => setRequireMfa(e.target.checked)} /> {t('settings.requireMfa')}
          </label>
          <div className="form-row">
            {field('deletion_grace_days', t('settings.deletionGrace'), { dir: 'ltr', numeric: true })}
            {field('code_validity_days', t('settings.codeValidity'), { dir: 'ltr', numeric: true })}
            {field('terms_version', t('settings.termsVersion'), { dir: 'ltr' })}
            {field('privacy_version', t('settings.privacyVersion'), { dir: 'ltr' })}
          </div>
        </fieldset>
        {write && (
          <div className="card form">
            <ReasonField value={reason} onChange={setReason} />
            <div><button className="btn btn-primary" disabled={busy || reason.trim().length < 3}>{t('common.save')}</button></div>
          </div>
        )}
      </form>
    </Guard>
  )
}
