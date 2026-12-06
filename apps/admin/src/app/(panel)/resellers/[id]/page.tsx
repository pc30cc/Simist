'use client'

import { use, useState } from 'react'
import { api } from '@/lib/api'
import { formatBps, toLatinDigits } from '@/lib/format'
import { useI18n } from '@/components/providers'
import { useSession } from '@/components/session'
import { Guard } from '@/components/shell'
import { Badge, ConfirmWithReason, CopyButton, Empty, ErrorBox, Loading, Ltr, Modal, ReasonField, SelectField, TextField, useAction, useLoad } from '@/components/ui'
import { BalanceTable, InviteLinkBox, PayoutTable, resellerTone, type Balance, type Payout, type Reseller } from '@/components/domain'

interface Detail extends Reseller {
  staff: { id: string; email: string; display_name: string; role: string; status: string; mfa_enabled: boolean }[]
  balances: Balance[]
  payouts: Payout[]
}

export default function ResellerPage({ params }: { params: Promise<{ id: string }> }) {
  const { id } = use(params)
  const { t, locale, branding } = useI18n()
  const { can } = useSession()
  const { data, error, loading, reload } = useLoad<Detail>(`/v1/admin/resellers/${id}`)
  const { run } = useAction()
  const [status, setStatus] = useState<string | null>(null)
  const [rotate, setRotate] = useState(false)
  const [addUser, setAddUser] = useState(false)
  const [editRate, setEditRate] = useState(false)
  const [rate, setRate] = useState('')
  const [from, setFrom] = useState('')
  const [to, setTo] = useState('')
  if (loading && !data) return <Loading />
  if (error) return <ErrorBox error={error} onRetry={reload} />
  if (!data) return null
  const write = can('resellers.write') && data.status !== 'CLOSED'
  const link = `https://${branding.public_domain}/r/${data.referral_code}`
  const csv = `/v1/admin/resellers/${id}/statement.csv?${new URLSearchParams({ ...(from && { from }), ...(to && { to }) })}`
  return (
    <Guard perm="resellers.read">
      <div className="page-head">
        <div>
          <h1>{data.display_name}</h1>
          <p className="muted small">{data.legal_name} · {data.city || '—'}</p>
        </div>
        <div className="row">
          <Badge tone={resellerTone(data.status)}>{t(`resellers.st_${data.status}`)}</Badge>
          {write && data.status === 'ACTIVE' && <button className="btn btn-sm" onClick={() => setStatus('SUSPENDED')}>{t('resellers.suspend')}</button>}
          {write && data.status === 'SUSPENDED' && <button className="btn btn-sm" onClick={() => setStatus('ACTIVE')}>{t('resellers.activate')}</button>}
          {write && <button className="btn btn-sm btn-danger" onClick={() => setStatus('CLOSED')}>{t('resellers.close')}</button>}
        </div>
      </div>
      <section className="card">
        <dl className="kv">
          <dt>{t('resellers.referralCode')}</dt><dd><Ltr mono>{data.referral_code}</Ltr></dd>
          <dt>{t('resellers.referralLink')}</dt><dd className="row"><Ltr mono>{link}</Ltr><CopyButton text={link} /></dd>
          <dt>{t('resellers.rate')}</dt><dd>{formatBps(data.commission_rate_bps, locale) ?? t('common.notSet')} {write && <button className="btn btn-sm" onClick={() => { setRate(data.commission_rate_bps?.toString() ?? ''); setEditRate(true) }}>{t('common.edit')}</button>}</dd>
          <dt>{t('resellers.contactEmail')}</dt><dd><Ltr>{data.contact_email || '—'}</Ltr></dd>
          <dt>{t('resellers.notes')}</dt><dd>{data.notes || '—'}</dd>
        </dl>
        {write && <div className="row"><button className="btn btn-sm" onClick={() => setRotate(true)}>{t('resellers.rotateCode')}</button></div>}
      </section>
      <section className="card" aria-labelledby="users-h">
        <div className="page-head"><h2 id="users-h">{t('resellers.users')}</h2>{write && <button className="btn btn-sm btn-primary" onClick={() => setAddUser(true)}>{t('resellers.addUser')}</button>}</div>
        {data.staff.length === 0 ? <Empty /> : (
          <ul>{data.staff.map((u) => <li key={u.id}>{u.display_name} · <Ltr>{u.email}</Ltr> · {t(`roles.${u.role}`)} · {t(`staff.st_${u.status}`)}</li>)}</ul>
        )}
      </section>
      <section className="card" aria-labelledby="bal-h">
        <h2 id="bal-h">{t('resellers.balances')}</h2>
        <BalanceTable balances={data.balances} />
        <div className="row">
          <label className="sr-only" htmlFor="from">{t('portal.statementFrom')}</label>
          <input id="from" type="date" value={from} onChange={(e) => setFrom(e.target.value)} dir="ltr" />
          <label className="sr-only" htmlFor="to">{t('portal.statementTo')}</label>
          <input id="to" type="date" value={to} onChange={(e) => setTo(e.target.value)} dir="ltr" />
          <a className="btn" href={csv} download>{t('resellers.statement')}</a>
        </div>
      </section>
      <section className="card" aria-labelledby="pay-h">
        <h2 id="pay-h">{t('resellers.payouts')}</h2>
        <PayoutTable payouts={data.payouts} onChange={reload} />
      </section>
      <ConfirmWithReason
        open={status !== null}
        title={status ? t(`resellers.st_${status}`) : ''}
        danger={status === 'CLOSED'}
        onClose={() => setStatus(null)}
        onConfirm={async (reason) => { if (await run(() => api('PATCH', `/v1/admin/resellers/${id}`, { status, reason }), t('common.done'))) { setStatus(null); reload() } }}
      />
      <ConfirmWithReason
        open={rotate}
        title={t('resellers.rotateCode')}
        note={t('resellers.rotateNote')}
        onClose={() => setRotate(false)}
        onConfirm={async (reason) => { if (await run(() => api('POST', `/v1/admin/resellers/${id}/referral-code`, { reason }), t('common.done'))) { setRotate(false); reload() } }}
      />
      <ConfirmWithReason
        open={editRate}
        title={t('resellers.rate')}
        note={t('resellers.rateHint')}
        extra={<TextField label={t('resellers.rate')} value={rate} onChange={setRate} inputMode="numeric" dir="ltr" name="rate" />}
        onClose={() => setEditRate(false)}
        onConfirm={async (reason) => {
          const v = rate.trim() === '' ? null : Number(toLatinDigits(rate))
          if (await run(() => api('PATCH', `/v1/admin/resellers/${id}`, { commission_rate_bps: v, reason }), t('common.done'))) { setEditRate(false); reload() }
        }}
      />
      <AddUser open={addUser} id={id} onClose={() => setAddUser(false)} onDone={reload} />
    </Guard>
  )
}

function AddUser({ open, id, onClose, onDone }: { open: boolean; id: string; onClose: () => void; onDone: () => void }) {
  const { t } = useI18n()
  const { busy, run } = useAction()
  const [email, setEmail] = useState('')
  const [name, setName] = useState('')
  const [role, setRole] = useState('reseller_staff')
  const [reason, setReason] = useState('')
  const [link, setLink] = useState('')
  const close = () => { setLink(''); setEmail(''); setName(''); setReason(''); onClose() }
  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    const r = await run(() => api<{ invite_url: string }>('POST', `/v1/admin/resellers/${id}/staff`, { email, display_name: name, role, reason }), t('common.done'))
    if (r) { setLink(r.invite_url); onDone() }
  }
  return (
    <Modal open={open} title={t('resellers.addUser')} onClose={close}>
      {link ? (<><InviteLinkBox url={link} /><button className="btn" onClick={close}>{t('common.close')}</button></>) : (
        <form className="form" onSubmit={submit}>
          <TextField label={t('common.email')} type="email" value={email} onChange={setEmail} dir="ltr" required name="email" />
          <TextField label={t('common.name')} value={name} onChange={setName} required name="display_name" />
          <SelectField label={t('common.role')} value={role} onChange={setRole} options={['reseller_staff', 'reseller_owner'].map((r) => ({ value: r, label: t(`roles.${r}`) }))} />
          <ReasonField value={reason} onChange={setReason} />
          <div className="row"><span className="spacer" /><button type="button" className="btn" onClick={close}>{t('common.cancel')}</button><button className="btn btn-primary" disabled={busy}>{t('common.create')}</button></div>
        </form>
      )}
    </Modal>
  )
}
