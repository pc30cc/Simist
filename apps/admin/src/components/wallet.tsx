'use client'

import { useState } from 'react'
import { api } from '@/lib/api'
import { parseMoney } from '@/lib/format'
import { useI18n } from './providers'
import { Badge, CurrencySelect, Empty, Modal, ReasonField, SelectField, Stat, TextField, useAction } from './ui'

export interface Wallet { id?: string; currency: string; balance_minor: number; credit_limit_minor?: number; available_minor?: number }
export interface WalletEntry { id: number; currency: string; amount_minor: number; balance_after: number; kind: string; reference: string; reason: string; created_by: string; created_at: string }
export interface CodeCounts { available: number; redeemed: number; expired: number; refunded: number }
export interface Code {
  id: string
  code?: string
  last4: string
  product_sku: string
  product_name_fa: string
  product_name_en: string
  status: 'AVAILABLE' | 'REDEEMED' | 'EXPIRED' | 'REFUNDED'
  expires_at: string
  created_at: string
  redeemed_at: string | null
  customer?: string
  unit_price_minor: number
  currency: string
  order_source: 'purchase' | 'gift'
}
export interface Topup { id: string; reseller: string; reseller_id: string; amount_minor: number; currency: string; reference: string; note: string; status: string; requested_at: string; decided_at: string | null; decision_reason: string | null }
export interface Package { id: string; name_fa: string; name_en: string; product_id: string; product_sku: string; product_name_fa: string; product_name_en: string; duration_days: number | null; code_count: number; price_minor: number; currency: string; price_usd_minor: number | null; active: boolean }

/** A package's prices per currency (toman always, dollars when set). */
export function packagePrices(p: Package): { currency: string; price_minor: number }[] {
  return [{ currency: p.currency, price_minor: p.price_minor }, ...(p.price_usd_minor ? [{ currency: 'USD', price_minor: p.price_usd_minor }] : [])]
}

/** Every wallet of an owner, one row of figures per currency (toman first). */
export function WalletList({ wallets, fallback, showCredit }: { wallets: Wallet[]; fallback: Wallet; showCredit?: boolean }) {
  const list = wallets.length ? [...wallets].sort((a, b) => (a.currency === 'IRT' ? -1 : b.currency === 'IRT' ? 1 : 0)) : [fallback]
  return <>{list.map((w) => <WalletStats key={w.currency} wallet={w} showCredit={showCredit} />)}</>
}

export const codeTone = (s: string) => (s === 'AVAILABLE' ? 'ok' : s === 'REDEEMED' ? 'accent' : s === 'EXPIRED' ? 'warn' : undefined)
export const topupTone = (s: string) => (s === 'APPROVED' ? 'ok' : s === 'REQUESTED' ? 'warn' : 'danger')

/** Balance, credit limit and buying power; a negative balance is shown as debt. */
export function WalletStats({ wallet, showCredit }: { wallet: Wallet; showCredit?: boolean }) {
  const { t, money } = useI18n()
  const debt = wallet.balance_minor < 0
  return (
    <div className="grid">
      <Stat label={t('wallet.balance')} value={<span className={debt ? 'text-danger' : undefined}>{money(wallet.balance_minor, wallet.currency)}{debt && <> <Badge tone="danger">{t('wallet.inDebt')}</Badge></>}</span>} />
      {showCredit && <Stat label={t('wallet.creditLimit')} value={wallet.credit_limit_minor ? money(wallet.credit_limit_minor, wallet.currency) : t('wallet.noCredit')} />}
      {showCredit && <Stat label={t('wallet.available')} value={money(wallet.available_minor ?? wallet.balance_minor, wallet.currency)} />}
    </div>
  )
}

export function WalletEntries({ entries, showAuthor }: { entries: WalletEntry[]; showAuthor?: boolean }) {
  const { t, money, date } = useI18n()
  if (entries.length === 0) return <Empty />
  return (
    <div className="table-wrap">
      <table>
        <thead>
          <tr>
            <th>{t('common.createdAt')}</th>
            <th>{t('wallet.kind')}</th>
            <th className="num">{t('wallet.amount')}</th>
            <th className="num">{t('wallet.balanceAfter')}</th>
            <th>{t('wallet.reference')}</th>
            <th>{t('common.reason')}</th>
            {showAuthor && <th>{t('wallet.by')}</th>}
          </tr>
        </thead>
        <tbody>
          {entries.map((e) => (
            <tr key={e.id}>
              <td className="nowrap">{date(e.created_at)}</td>
              <td>{t(`wallet.kind_${e.kind}`)}</td>
              <td className={`num ${e.amount_minor < 0 ? 'text-danger' : 'text-ok'}`}><bdi>{e.amount_minor > 0 ? '+' : ''}{money(e.amount_minor, e.currency)}</bdi></td>
              <td className="num">{money(e.balance_after, e.currency)}</td>
              <td><bdi dir="ltr">{e.reference || '—'}</bdi></td>
              <td className="small">{e.reason}</td>
              {showAuthor && <td className="small">{e.created_by || '—'}</td>}
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  )
}

/** Credit or debit a reseller's or a customer's wallet (admins with wallets.manage). */
export function AdjustWallet({ target, currency: initial, open, onClose, onDone }: {
  target: { reseller_id: string } | { account_id: string }
  currency: string
  open: boolean
  onClose: () => void
  onDone: () => void
}) {
  const { t } = useI18n()
  const { busy, run } = useAction()
  const [dir, setDir] = useState('credit')
  const [currency, setCurrency] = useState(initial)
  const [amount, setAmount] = useState('')
  const [ref, setRef] = useState('')
  const [reason, setReason] = useState('')
  const minor = parseMoney(amount, currency)
  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    if (!minor) return
    const body = { ...target, amount_minor: dir === 'credit' ? minor : -minor, currency, reference: ref.trim(), reason }
    if (await run(() => api('POST', '/v1/admin/wallets/adjust', body, { idempotent: true }), t('wallet.adjusted'))) {
      setAmount('')
      setRef('')
      setReason('')
      onDone()
      onClose()
    }
  }
  return (
    <Modal open={open} title={t('wallet.adjustTitle')} onClose={onClose}>
      <form className="form" onSubmit={submit}>
        <SelectField label={t('wallet.direction')} value={dir} onChange={setDir} options={[{ value: 'credit', label: t('wallet.credit') }, { value: 'debit', label: t('wallet.debit') }]} name="direction" />
        <CurrencySelect value={currency} onChange={setCurrency} />
        <TextField label={`${t('wallet.amount')} (${t(`currency.${currency}`)})`} value={amount} onChange={setAmount} inputMode="decimal" dir="ltr" required name="amount" />
        <TextField label={t('wallet.reference')} value={ref} onChange={setRef} dir="ltr" maxLength={120} name="reference" />
        <ReasonField value={reason} onChange={setReason} />
        <p className="muted small">{t('wallet.manualNote')}</p>
        <div className="row">
          <button className="btn btn-primary" disabled={busy || !minor || reason.trim().length < 3}>{t('common.save')}</button>
          <button type="button" className="btn" onClick={onClose}>{t('common.cancel')}</button>
        </div>
      </form>
    </Modal>
  )
}

/** The usable codes of a list, one per line, for copying or printing. */
export function codesText(codes: Code[]): string {
  return codes.filter((c) => c.code).map((c) => c.code).join('\n')
}
