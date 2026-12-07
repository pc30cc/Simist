'use client'

import { useState } from 'react'
import { api, qs } from '@/lib/api'
import { parseMoney } from '@/lib/format'
import { useI18n } from '@/components/providers'
import { Guard } from '@/components/shell'
import { useSession } from '@/components/session'
import { Badge, CurrencySelect, Empty, ErrorBox, Loading, Notice, Pager, TextField, useAction, useLoad } from '@/components/ui'
import { WalletEntries, WalletList, topupTone, type Topup, type Wallet, type WalletEntry } from '@/components/wallet'

export default function ResellerWallet() {
  const { t, money, date } = useI18n()
  const { can } = useSession()
  const [offset, setOffset] = useState(0)
  const w = useLoad<{ wallet: Wallet; wallets: Wallet[]; entries: { items: WalletEntry[]; total: number; limit: number; offset: number } }>(`/v1/portal/wallet${qs({ offset })}`)
  const tops = useLoad<{ items: Topup[] }>('/v1/portal/topups')
  const { busy, run } = useAction()
  const [amount, setAmount] = useState('')
  const [ref, setRef] = useState('')
  const [note, setNote] = useState('')
  const [currency, setCurrency] = useState('IRT')
  const minor = parseMoney(amount, currency)
  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    if (!minor) return
    if (await run(() => api('POST', '/v1/portal/topups', { amount_minor: minor, currency, reference: ref.trim(), note: note.trim() }), t('wallet.requestSent'))) {
      setAmount('')
      setRef('')
      setNote('')
      tops.reload()
    }
  }
  return (
    <Guard perm="portal.view">
      <div className="page-head"><h1>{t('wallet.title')}</h1></div>
      {w.loading && !w.data && <Loading />}
      {w.error ? <ErrorBox error={w.error} onRetry={w.reload} /> : null}
      {w.data && <WalletList wallets={w.data.wallets} fallback={w.data.wallet} showCredit />}
      {can('portal.wallet') && (
        <section className="card" aria-labelledby="top-h">
          <h2 id="top-h">{t('wallet.topupRequest')}</h2>
          <Notice>{t('wallet.topupIntro')}</Notice>
          <form className="form" onSubmit={submit}>
            <div className="form-row">
              <CurrencySelect value={currency} onChange={setCurrency} />
              <TextField label={`${t('wallet.amount')} (${t(`currency.${currency}`)})`} value={amount} onChange={setAmount} inputMode="decimal" dir="ltr" required name="amount" />
              <TextField label={t('wallet.reference')} value={ref} onChange={setRef} dir="ltr" required maxLength={120} name="reference" />
            </div>
            <TextField label={t('wallet.note')} value={note} onChange={setNote} maxLength={500} name="note" />
            <div><button className="btn btn-primary" disabled={busy || !minor || !ref.trim()}>{t('common.save')}</button></div>
          </form>
        </section>
      )}
      <section className="card" aria-labelledby="req-h">
        <h2 id="req-h">{t('wallet.topups')}</h2>
        {tops.data && (tops.data.items.length === 0 ? <Empty /> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>{t('common.createdAt')}</th><th className="num">{t('wallet.amount')}</th><th>{t('wallet.reference')}</th><th>{t('common.status')}</th><th>{t('common.reason')}</th></tr></thead>
              <tbody>
                {tops.data.items.map((r) => (
                  <tr key={r.id}>
                    <td className="nowrap">{date(r.requested_at)}</td>
                    <td className="num">{money(r.amount_minor, r.currency)}</td>
                    <td><bdi dir="ltr">{r.reference}</bdi></td>
                    <td><Badge tone={topupTone(r.status)}>{t(`wallet.st_${r.status}`)}</Badge></td>
                    <td className="small">{r.decision_reason ?? '—'}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        ))}
      </section>
      <section className="card" aria-labelledby="ent-h">
        <h2 id="ent-h">{t('wallet.entries')}</h2>
        {w.data && <WalletEntries entries={w.data.entries.items} />}
        {w.data && <Pager total={w.data.entries.total} limit={w.data.entries.limit} offset={w.data.entries.offset} onOffset={setOffset} />}
      </section>
    </Guard>
  )
}
