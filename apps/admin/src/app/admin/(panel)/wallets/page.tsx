'use client'

import { useState } from 'react'
import Link from 'next/link'
import { api } from '@/lib/api'
import { useI18n } from '@/components/providers'
import { Guard } from '@/components/shell'
import { Badge, ConfirmWithReason, Empty, ErrorBox, Loading, Notice, useAction, useLoad } from '@/components/ui'
import { topupTone, type Topup } from '@/components/wallet'

interface Debtor { reseller_id: string; reseller: string; currency: string; balance_minor: number; credit_limit_minor: number; since: string }

// Finance's desk: reported transfers to check, and who owes what.
export default function WalletsPage() {
  const { t, money, date } = useI18n()
  const [status, setStatus] = useState('REQUESTED')
  const tops = useLoad<{ items: Topup[] }>(`/v1/admin/wallet-topups?status=${status}`)
  const debt = useLoad<{ items: Debtor[] }>('/v1/admin/wallets/debtors')
  const { run } = useAction()
  const [decide, setDecide] = useState<{ r: Topup; approve: boolean } | null>(null)
  return (
    <Guard perm="wallets.manage">
      <div className="page-head"><h1>{t('nav.wallets')}</h1></div>
      <Notice>{t('wallet.manualNote')}</Notice>
      <section className="card" aria-labelledby="tp-h">
        <div className="page-head">
          <h2 id="tp-h">{t('wallet.topups')}</h2>
          <select aria-label={t('common.status')} value={status} onChange={(e) => setStatus(e.target.value)}>
            {['REQUESTED', 'APPROVED', 'REJECTED'].map((s) => <option key={s} value={s}>{t(`wallet.st_${s}`)}</option>)}
          </select>
        </div>
        {tops.loading && !tops.data && <Loading />}
        {tops.error ? <ErrorBox error={tops.error} onRetry={tops.reload} /> : null}
        {tops.data && (tops.data.items.length === 0 ? <p className="muted">{t('wallet.noneWaiting')}</p> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>{t('common.createdAt')}</th><th>{t('wallet.reseller')}</th><th className="num">{t('wallet.amount')}</th><th>{t('wallet.reference')}</th><th>{t('wallet.note')}</th><th>{t('common.status')}</th><th /></tr></thead>
              <tbody>
                {tops.data.items.map((r) => (
                  <tr key={r.id}>
                    <td className="nowrap">{date(r.requested_at)}</td>
                    <td><Link href={`/admin/resellers/${r.reseller_id}`}>{r.reseller}</Link></td>
                    <td className="num">{money(r.amount_minor, r.currency)}</td>
                    <td><bdi dir="ltr" className="mono">{r.reference}</bdi></td>
                    <td className="small">{r.note || '—'}</td>
                    <td><Badge tone={topupTone(r.status)}>{t(`wallet.st_${r.status}`)}</Badge>{r.decision_reason && <div className="small muted">{r.decision_reason}</div>}</td>
                    <td className="nowrap">
                      {r.status === 'REQUESTED' && (
                        <span className="row">
                          <button className="btn btn-sm btn-primary" onClick={() => setDecide({ r, approve: true })}>{t('wallet.approve')}</button>
                          <button className="btn btn-sm btn-danger" onClick={() => setDecide({ r, approve: false })}>{t('wallet.reject')}</button>
                        </span>
                      )}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        ))}
      </section>
      <section className="card" aria-labelledby="db-h">
        <h2 id="db-h">{t('wallet.debtors')}</h2>
        {debt.data && (debt.data.items.length === 0 ? <p className="muted">{t('wallet.noDebtors')}</p> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>{t('wallet.reseller')}</th><th className="num">{t('wallet.balance')}</th><th className="num">{t('wallet.creditLimit')}</th><th>{t('wallet.since')}</th></tr></thead>
              <tbody>
                {debt.data.items.map((d) => (
                  <tr key={d.reseller_id + d.currency}>
                    <td><Link href={`/admin/resellers/${d.reseller_id}`}>{d.reseller}</Link></td>
                    <td className="num text-danger">{money(d.balance_minor, d.currency)}</td>
                    <td className="num">{money(d.credit_limit_minor, d.currency)}</td>
                    <td className="nowrap">{date(d.since, false)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        ))}
        {debt.data === null && !debt.error && <Empty />}
      </section>
      <ConfirmWithReason
        open={decide !== null}
        title={decide ? t(decide.approve ? 'wallet.approveTitle' : 'wallet.rejectTitle', { amount: money(decide.r.amount_minor, decide.r.currency), who: decide.r.reseller }) : ''}
        confirmLabel={decide?.approve ? t('wallet.approve') : t('wallet.reject')}
        danger={!decide?.approve}
        onClose={() => setDecide(null)}
        onConfirm={async (reason) => {
          if (!decide) return false
          const ok = await run(() => api('POST', `/v1/admin/wallet-topups/${decide.r.id}/${decide.approve ? 'approve' : 'reject'}`, { reason }, { idempotent: true }), t('wallet.decided'))
          if (ok) {
            setDecide(null)
            tops.reload()
            debt.reload()
          }
        }}
      />
    </Guard>
  )
}
