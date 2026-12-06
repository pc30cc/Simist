'use client'

import { useState } from 'react'
import { api, qs } from '@/lib/api'
import { formatBps } from '@/lib/format'
import { useI18n } from '@/components/providers'
import { useSession } from '@/components/session'
import { Guard } from '@/components/shell'
import { PayoutTable, stateTone, type Payout } from '@/components/domain'
import { Badge, ConfirmWithReason, Empty, ErrorBox, Loading, Notice, Pager, useAction, useLoad } from '@/components/ui'

interface Entry {
  id: string
  reseller_name: string
  customer: string
  kind: string
  environment: string
  base_minor: number
  rate_bps: number
  amount_minor: number
  currency: string
  state: string
  created_at: string
  payout_id: string | null
}

const states = ['PENDING', 'ELIGIBLE', 'APPROVED', 'PAYABLE', 'PAID', 'REVERSED']

export default function CommissionsPage() {
  const { t } = useI18n()
  const [tab, setTab] = useState<'ledger' | 'payouts'>('ledger')
  return (
    <Guard perm="resellers.read">
      <div className="page-head"><h1>{t('commissions.title')}</h1></div>
      <div className="tabs" role="tablist">
        <button role="tab" aria-selected={tab === 'ledger'} onClick={() => setTab('ledger')}>{t('commissions.ledger')}</button>
        <button role="tab" aria-selected={tab === 'payouts'} onClick={() => setTab('payouts')}>{t('commissions.payouts')}</button>
      </div>
      {tab === 'ledger' ? <Ledger /> : <Payouts />}
    </Guard>
  )
}

function Ledger() {
  const { t, money, date, locale } = useI18n()
  const { can } = useSession()
  const { run } = useAction()
  const [state, setState] = useState('ELIGIBLE')
  const [env, setEnv] = useState('')
  const [offset, setOffset] = useState(0)
  const [sel, setSel] = useState<string[]>([])
  const [approve, setApprove] = useState(false)
  const [reverse, setReverse] = useState<string | null>(null)
  const { data, error, loading, reload } = useLoad<{ items: Entry[]; total: number; limit: number; offset: number }>(
    `/v1/admin/commissions${qs({ state, environment: env, offset, limit: 50 })}`,
  )
  const manage = can('commissions.manage')
  const selectable = (e: Entry) => manage && e.state === 'ELIGIBLE'
  return (
    <>
      <div className="card row">
        <select aria-label={t('commissions.state')} value={state} onChange={(e) => { setState(e.target.value); setOffset(0); setSel([]) }}>
          <option value="">{t('common.all')}</option>
          {states.map((s) => <option key={s} value={s}>{t(`commissions.st_${s}`)}</option>)}
        </select>
        <select aria-label={t('accounts.environment')} value={env} onChange={(e) => { setEnv(e.target.value); setOffset(0) }}>
          <option value="">{t('common.all')}</option>
          <option value="production">{t('accounts.env_production')}</option>
          <option value="sandbox">{t('accounts.env_sandbox')}</option>
        </select>
        <span className="spacer" />
        {manage && <button className="btn btn-primary" disabled={sel.length === 0} onClick={() => setApprove(true)}>{t('commissions.approveSelected')} ({sel.length})</button>}
      </div>
      {loading && <Loading />}
      {error ? <ErrorBox error={error} onRetry={reload} /> : null}
      {data && (data.items.length === 0 ? <Empty /> : (
        <div className="table-wrap">
          <table>
            <thead>
              <tr>
                {manage && <th><input type="checkbox" aria-label={t('commissions.selectAll')} checked={sel.length > 0 && sel.length === data.items.filter(selectable).length} onChange={(e) => setSel(e.target.checked ? data.items.filter(selectable).map((x) => x.id) : [])} /></th>}
                <th>{t('commissions.reseller')}</th><th>{t('commissions.customer')}</th><th>{t('commissions.kind')}</th><th>{t('accounts.environment')}</th><th className="num">{t('commissions.base')}</th><th className="num">{t('commissions.rate')}</th><th className="num">{t('commissions.amount')}</th><th>{t('commissions.state')}</th><th>{t('common.createdAt')}</th>{manage && <th>{t('common.actions')}</th>}
              </tr>
            </thead>
            <tbody>
              {data.items.map((e) => (
                <tr key={e.id}>
                  {manage && <td>{selectable(e) && <input type="checkbox" aria-label={e.id} checked={sel.includes(e.id)} onChange={(ev) => setSel(ev.target.checked ? [...sel, e.id] : sel.filter((x) => x !== e.id))} />}</td>}
                  <td>{e.reseller_name}</td>
                  <td><bdi dir="ltr">{e.customer}</bdi></td>
                  <td>{t(`commissions.kind_${e.kind}`)}</td>
                  <td>{t(`accounts.env_${e.environment}`)}</td>
                  <td className="num">{money(e.base_minor, e.currency)}</td>
                  <td className="num">{formatBps(e.rate_bps, locale)}</td>
                  <td className="num">{money(e.amount_minor, e.currency)}</td>
                  <td><Badge tone={stateTone(e.state)}>{t(`commissions.st_${e.state}`)}</Badge></td>
                  <td className="nowrap">{date(e.created_at, false)}</td>
                  {manage && <td>{['PENDING', 'ELIGIBLE', 'APPROVED'].includes(e.state) && !e.payout_id && <button className="btn btn-sm btn-danger" onClick={() => setReverse(e.id)}>{t('commissions.reverse')}</button>}</td>}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ))}
      {data && <Pager total={data.total} limit={data.limit} offset={data.offset} onOffset={setOffset} />}
      <ConfirmWithReason
        open={approve}
        title={`${t('commissions.approveSelected')} (${sel.length})`}
        onClose={() => setApprove(false)}
        onConfirm={async (reason) => {
          if (await run(() => api('POST', '/v1/admin/commissions/approve', { entry_ids: sel, reason }, { idempotent: true }), t('common.done'))) { setApprove(false); setSel([]); reload() }
        }}
      />
      <ConfirmWithReason
        open={reverse !== null}
        title={t('commissions.reverse')}
        danger
        onClose={() => setReverse(null)}
        onConfirm={async (reason) => {
          if (await run(() => api('POST', `/v1/admin/commissions/${reverse}/reverse`, { reason }, { idempotent: true }), t('common.done'))) { setReverse(null); reload() }
        }}
      />
    </>
  )
}

function Payouts() {
  const { t } = useI18n()
  const [status, setStatus] = useState('REQUESTED')
  const { data, error, loading, reload } = useLoad<{ items: Payout[] }>(`/v1/admin/payouts${qs({ status })}`)
  return (
    <>
      <div className="card row">
        <select aria-label={t('common.status')} value={status} onChange={(e) => setStatus(e.target.value)}>
          <option value="">{t('common.all')}</option>
          {['REQUESTED', 'APPROVED', 'PAID', 'REJECTED'].map((s) => <option key={s} value={s}>{t(`commissions.payoutStatus_${s}`)}</option>)}
        </select>
      </div>
      <Notice>{t('commissions.manualOnly')}</Notice>
      {loading && <Loading />}
      {error ? <ErrorBox error={error} onRetry={reload} /> : null}
      {data && <PayoutTable payouts={data.items} onChange={reload} />}
    </>
  )
}
