'use client'

import { useState } from 'react'
import { api, qs } from '@/lib/api'
import { formatBps } from '@/lib/format'
import { useI18n } from '@/components/providers'
import { Guard } from '@/components/shell'
import { PayoutTable, stateTone, type Payout } from '@/components/domain'
import { Badge, Empty, ErrorBox, Loading, Notice, Pager, TextField, useAction, useLoad } from '@/components/ui'

interface Entry { id: string; customer: string; kind: string; environment: string; base_minor: number; rate_bps: number; amount_minor: number; currency: string; state: string; created_at: string }

export default function PortalFinancePage() {
  const { t, money, date, locale } = useI18n()
  const [offset, setOffset] = useState(0)
  const [state, setState] = useState('')
  const entries = useLoad<{ items: Entry[]; total: number; limit: number; offset: number }>(`/v1/portal/commissions${qs({ offset, state, limit: 50 })}`)
  const payouts = useLoad<{ items: Payout[] }>('/v1/portal/payouts')
  const { busy, run } = useAction()
  const [currency, setCurrency] = useState('IRR')
  const [from, setFrom] = useState('')
  const [to, setTo] = useState('')
  const csv = `/v1/portal/statement.csv?${new URLSearchParams({ ...(from && { from }), ...(to && { to }) })}`
  return (
    <Guard perm="portal.finance">
      <div className="page-head"><h1>{t('portal.finance')}</h1></div>
      <Notice>{t('commissions.manualOnly')}</Notice>
      <section className="card" aria-labelledby="req-h">
        <h2 id="req-h">{t('portal.requestPayout')}</h2>
        <form
          className="row"
          onSubmit={async (e) => {
            e.preventDefault()
            if (await run(() => api('POST', '/v1/portal/payouts', { currency }, { idempotent: true }), t('portal.requested'))) {
              payouts.reload()
              entries.reload()
            }
          }}
        >
          <TextField label={t('portal.payoutCurrency')} value={currency} onChange={(v) => setCurrency(v.toUpperCase())} dir="ltr" maxLength={3} name="currency" />
          <button className="btn btn-primary" disabled={busy}>{t('portal.requestPayout')}</button>
        </form>
      </section>
      <section className="card" aria-labelledby="pay-h">
        <h2 id="pay-h">{t('commissions.payouts')}</h2>
        {payouts.loading && !payouts.data && <Loading />}
        {payouts.data && <PayoutTable payouts={payouts.data.items} onChange={payouts.reload} portal />}
      </section>
      <section className="card" aria-labelledby="led-h">
        <div className="page-head">
          <h2 id="led-h">{t('commissions.ledger')}</h2>
          <div className="row">
            <select aria-label={t('commissions.state')} value={state} onChange={(e) => { setState(e.target.value); setOffset(0) }}>
              <option value="">{t('common.all')}</option>
              {['PENDING', 'ELIGIBLE', 'APPROVED', 'PAYABLE', 'PAID', 'REVERSED'].map((s) => <option key={s} value={s}>{t(`commissions.st_${s}`)}</option>)}
            </select>
            <label className="sr-only" htmlFor="pf">{t('portal.statementFrom')}</label>
            <input id="pf" type="date" dir="ltr" value={from} onChange={(e) => setFrom(e.target.value)} />
            <label className="sr-only" htmlFor="pt">{t('portal.statementTo')}</label>
            <input id="pt" type="date" dir="ltr" value={to} onChange={(e) => setTo(e.target.value)} />
            <a className="btn" href={csv} download>{t('resellers.statement')}</a>
          </div>
        </div>
        {entries.error ? <ErrorBox error={entries.error} onRetry={entries.reload} /> : null}
        {entries.data && (entries.data.items.length === 0 ? <Empty /> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>{t('commissions.customer')}</th><th>{t('commissions.kind')}</th><th>{t('accounts.environment')}</th><th className="num">{t('commissions.base')}</th><th className="num">{t('commissions.rate')}</th><th className="num">{t('commissions.amount')}</th><th>{t('commissions.state')}</th><th>{t('common.createdAt')}</th></tr></thead>
              <tbody>
                {entries.data.items.map((e) => (
                  <tr key={e.id}>
                    <td><bdi dir="ltr">{e.customer}</bdi></td>
                    <td>{t(`commissions.kind_${e.kind}`)}</td>
                    <td>{t(`accounts.env_${e.environment}`)}</td>
                    <td className="num">{money(e.base_minor, e.currency)}</td>
                    <td className="num">{formatBps(e.rate_bps, locale)}</td>
                    <td className="num">{money(e.amount_minor, e.currency)}</td>
                    <td><Badge tone={stateTone(e.state)}>{t(`commissions.st_${e.state}`)}</Badge></td>
                    <td className="nowrap">{date(e.created_at, false)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        ))}
        {entries.data && <Pager total={entries.data.total} limit={entries.data.limit} offset={entries.data.offset} onOffset={setOffset} />}
      </section>
    </Guard>
  )
}
