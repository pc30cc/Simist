'use client'

// Shared pieces of several panel pages (Next.js page files may export only the page itself).
import { useState } from 'react'
import { api } from '@/lib/api'
import { useI18n } from './providers'
import { useSession } from './session'
import { Badge, ConfirmWithReason, CopyButton, Empty, Notice, TextField, useAction } from './ui'

export interface Account {
  id: string
  email: string
  locale: string
  status: string
  created_via: string
  created_at: string
  entitled: boolean
  email_verified: boolean
  deletion_due_at: string | null
  attribution: { reseller_id: string; reseller_name: string; source: string; window_ends_at: string } | null
}

export interface Case {
  id: string
  number: number
  account_id: string | null
  account_email: string | null
  subject: string
  category: string
  status: string
  priority: string
  assigned_to: string | null
  assignee_name: string | null
  created_at: string
  updated_at: string
}
export const caseTone = (s: string) => (s === 'OPEN' ? 'warn' : s === 'WAITING' ? 'accent' : s === 'RESOLVED' ? 'ok' : undefined)
export const caseCategories = ['os_restriction', 'permission', 'transport', 'billing', 'product_defect', 'other']

export interface Reseller {
  id: string
  legal_name: string
  display_name: string
  city: string
  contact_email: string
  status: string
  referral_code: string
  commission_rate_bps: number | null
  notes: string
  created_at: string
  attributed_accounts: number
}
export const resellerTone = (s: string) => (s === 'ACTIVE' ? 'ok' : s === 'SUSPENDED' ? 'warn' : 'danger')

export function InviteLinkBox({ url }: { url: string }) {
  const { t } = useI18n()
  return (
    <Notice kind="ok">
      <p>{t('resellers.inviteLink')}</p>
      <div className="row">
        <code className="mono ltr" dir="ltr">{url}</code>
        <CopyButton text={url} />
      </div>
    </Notice>
  )
}

export interface Balance { environment: string; currency: string; state: string; amount_minor: number; count: number }
export interface Payout {
  id: string
  reseller_id: string
  reseller_name: string
  status: string
  amount_minor: number
  currency: string
  requested_at: string
  decided_at: string | null
  paid_reference: string | null
  paid_at: string | null
  note: string
  entry_count: number
}

export const stateTone = (s: string) =>
  s === 'PAID' ? 'ok' : s === 'REVERSED' ? 'danger' : s === 'APPROVED' || s === 'PAYABLE' ? 'accent' : s === 'ELIGIBLE' ? 'warn' : undefined

export function BalanceTable({ balances }: { balances: Balance[] }) {
  const { t, money, num } = useI18n()
  if (balances.length === 0) return <Empty />
  return (
    <div className="table-wrap">
      <table>
        <thead><tr><th>{t('accounts.environment')}</th><th>{t('commissions.state')}</th><th className="num">{t('commissions.entries')}</th><th className="num">{t('commissions.amount')}</th></tr></thead>
        <tbody>
          {balances.map((b) => (
            <tr key={b.environment + b.currency + b.state}>
              <td>{t(`accounts.env_${b.environment}`)}</td>
              <td><Badge tone={stateTone(b.state)}>{t(`commissions.st_${b.state}`)}</Badge></td>
              <td className="num">{num(b.count)}</td>
              <td className="num">{money(b.amount_minor, b.currency)}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  )
}

/** Payout requests with the finance actions (approve, reject, record a manual transfer) when allowed. */
export function PayoutTable({ payouts, onChange, portal }: { payouts: Payout[]; onChange: () => void; portal?: boolean }) {
  const { t, money, date, num } = useI18n()
  const { can } = useSession()
  const { run } = useAction()
  const [act, setAct] = useState<{ p: Payout; kind: 'approve' | 'reject' | 'mark-paid' } | null>(null)
  const [ref, setRef] = useState('')
  const manage = !portal && can('commissions.manage')
  if (payouts.length === 0) return <Empty />
  return (
    <>
      {manage && <Notice kind="warn">{t('commissions.manualOnly')}</Notice>}
      <div className="table-wrap">
        <table>
          <thead><tr>{!portal && <th>{t('commissions.reseller')}</th>}<th>{t('common.status')}</th><th className="num">{t('commissions.amount')}</th><th className="num">{t('commissions.entries')}</th><th>{t('commissions.requestedAt')}</th><th>{t('commissions.paidReference')}</th>{manage && <th>{t('common.actions')}</th>}</tr></thead>
          <tbody>
            {payouts.map((p) => (
              <tr key={p.id}>
                {!portal && <td>{p.reseller_name}</td>}
                <td><Badge tone={p.status === 'PAID' ? 'ok' : p.status === 'REJECTED' ? 'danger' : 'warn'}>{t(`commissions.payoutStatus_${p.status}`)}</Badge></td>
                <td className="num">{money(p.amount_minor, p.currency)}</td>
                <td className="num">{num(p.entry_count)}</td>
                <td className="nowrap">{date(p.requested_at)}</td>
                <td><bdi dir="ltr" className="mono">{p.paid_reference ?? '—'}</bdi></td>
                {manage && (
                  <td className="row">
                    {p.status === 'REQUESTED' && <button className="btn btn-sm btn-primary" onClick={() => setAct({ p, kind: 'approve' })}>{t('commissions.approve')}</button>}
                    {(p.status === 'REQUESTED' || p.status === 'APPROVED') && <button className="btn btn-sm btn-danger" onClick={() => setAct({ p, kind: 'reject' })}>{t('commissions.reject')}</button>}
                    {p.status === 'APPROVED' && <button className="btn btn-sm" onClick={() => { setRef(''); setAct({ p, kind: 'mark-paid' }) }}>{t('commissions.markPaid')}</button>}
                  </td>
                )}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <ConfirmWithReason
        open={act !== null}
        title={act ? `${t(act.kind === 'approve' ? 'commissions.approve' : act.kind === 'reject' ? 'commissions.reject' : 'commissions.markPaid')} — ${money(act.p.amount_minor, act.p.currency)}` : ''}
        danger={act?.kind === 'reject'}
        note={act?.kind === 'mark-paid' ? t('commissions.manualOnly') : undefined}
        extra={act?.kind === 'mark-paid' ? <TextField label={t('commissions.paidReference')} value={ref} onChange={setRef} dir="ltr" required name="paid_reference" /> : undefined}
        onClose={() => setAct(null)}
        onConfirm={async (reason) => {
          const body = act!.kind === 'mark-paid' ? { reason, paid_reference: ref.trim() } : { reason }
          if (await run(() => api('POST', `/v1/admin/payouts/${act!.p.id}/${act!.kind}`, body, { idempotent: true }), t('common.done'))) {
            setAct(null)
            onChange()
          }
        }}
      />
    </>
  )
}
