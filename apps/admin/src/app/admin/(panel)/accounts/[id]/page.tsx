'use client'

import { use, useState } from 'react'
import { api } from '@/lib/api'
import { parseMoney, toLatinDigits } from '@/lib/format'
import { useI18n } from '@/components/providers'
import { useSession } from '@/components/session'
import { AdjustWallet, WalletEntries, WalletStats, type Wallet, type WalletEntry } from '@/components/wallet'
import { Guard } from '@/components/shell'
import { Badge, ConfirmWithReason, Empty, ErrorBox, Loading, Ltr, Modal, Notice, ReasonField, SelectField, TextField, useAction, useLoad } from '@/components/ui'
import type { Account } from '@/components/domain'

interface Grant {
  id: string
  product_sku: string | null
  source: string
  starts_at: string
  ends_at: string | null
  reason: string
  created_by: string
  revoked_at: string | null
  active: boolean
}
interface Purchase {
  id: string
  product_sku: string
  environment: string
  external_ref: string
  amount_minor: number
  currency: string
  occurred_at: string
  refunds: { id: string; amount_minor: number; external_ref: string; occurred_at: string }[]
}
interface Pair {
  id: string
  gateway_os: string
  gateway_app_version: string
  companion_os: string
  companion_app_version: string
  compatibility: string
  assigned_at: string
  released_at: string | null
}
interface Detail extends Account {
  entitlements: Grant[]
  purchases: Purchase[]
  device_pairs: Pair[]
}
interface Product {
  id: string
  sku: string
  name_fa: string
  name_en: string
  active: boolean
}

export default function AccountPage({ params }: { params: Promise<{ id: string }> }) {
  const { id } = use(params)
  const { t, date, money } = useI18n()
  const { can } = useSession()
  const { data, error, loading, reload } = useLoad<Detail>(`/v1/admin/accounts/${id}`)
  const { run } = useAction()
  const [grantOpen, setGrantOpen] = useState(false)
  const [saleOpen, setSaleOpen] = useState(false)
  const [revoke, setRevoke] = useState<string | null>(null)
  const [refund, setRefund] = useState<Purchase | null>(null)
  const [status, setStatus] = useState<string | null>(null)
  if (loading && !data) return <Loading />
  if (error) return <ErrorBox error={error} onRetry={reload} />
  if (!data) return null
  return (
    <Guard perm="accounts.read">
      <div className="page-head">
        <div>
          <h1>
            <Ltr>{data.email}</Ltr>
          </h1>
          <p className="muted small">
            {t(`accounts.status_${data.status}`)} · {t('accounts.via')}: {t(`accounts.via_${data.created_via}`)} · {date(data.created_at)} ·{' '}
            {data.email_verified ? <Badge tone="ok">{t('accounts.verified')}</Badge> : <Badge tone="warn">{t('accounts.unverified')}</Badge>}
            {data.deletion_due_at && <> · {t('my.deletionPending', { date: date(data.deletion_due_at, false) })}</>}
          </p>
        </div>
        {can('accounts.write') && data.status !== 'DELETED' && (
          <button className="btn" onClick={() => setStatus(data.status === 'ACTIVE' ? 'DELETION_REQUESTED' : 'ACTIVE')}>
            {data.status === 'ACTIVE' ? t('accounts.markDeletion') : t('accounts.markActive')}
          </button>
        )}
      </div>
      {data.attribution && (
        <Notice>
          {t('accounts.attribution')}: <strong>{data.attribution.reseller_name}</strong> ({t(`portal.source_${data.attribution.source}`)}) —{' '}
          {t('portal.windowEnds')}: {date(data.attribution.window_ends_at, false)}
        </Notice>
      )}

      <section className="card" aria-labelledby="ent-h">
        <div className="page-head">
          <h2 id="ent-h">{t('accounts.entitlements')}</h2>
          {can('entitlements.adjust') && data.status === 'ACTIVE' && (
            <button className="btn btn-primary btn-sm" onClick={() => setGrantOpen(true)}>
              {t('accounts.grant')}
            </button>
          )}
        </div>
        {data.entitlements.length === 0 ? <Empty /> : (
          <div className="table-wrap">
            <table>
              <thead>
                <tr>
                  <th>{t('accounts.source')}</th>
                  <th>{t('accounts.product')}</th>
                  <th>{t('accounts.starts')}</th>
                  <th>{t('accounts.ends')}</th>
                  <th>{t('common.status')}</th>
                  <th>{t('common.reason')}</th>
                  <th>{t('common.actions')}</th>
                </tr>
              </thead>
              <tbody>
                {data.entitlements.map((g) => (
                  <tr key={g.id}>
                    <td>{t(`accounts.source_${g.source}`)}</td>
                    <td><Ltr mono>{g.product_sku ?? '—'}</Ltr></td>
                    <td className="nowrap">{date(g.starts_at, false)}</td>
                    <td className="nowrap">{g.ends_at ? date(g.ends_at, false) : '∞'}</td>
                    <td>
                      {g.revoked_at ? <Badge tone="danger">{t('accounts.revoked')}</Badge> : g.active ? <Badge tone="ok">{t('accounts.active')}</Badge> : <Badge>{t('accounts.inactive')}</Badge>}
                    </td>
                    <td className="small">{g.reason} <span className="muted">({g.created_by})</span></td>
                    <td>
                      {can('entitlements.adjust') && g.source === 'manual_adjustment' && !g.revoked_at && (
                        <button className="btn btn-sm btn-danger" onClick={() => setRevoke(g.id)}>
                          {t('accounts.revoke')}
                        </button>
                      )}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>

      <AccountWallet accountId={id} />
      <section className="card" aria-labelledby="pur-h">
        <div className="page-head">
          <h2 id="pur-h">{t('accounts.purchases')}</h2>
          {can('purchases.record') && data.status === 'ACTIVE' && (
            <button className="btn btn-sm" onClick={() => setSaleOpen(true)}>
              {t('accounts.recordSale')}
            </button>
          )}
        </div>
        {data.purchases.length === 0 ? <Empty /> : (
          <div className="table-wrap">
            <table>
              <thead>
                <tr>
                  <th>{t('accounts.externalRef')}</th>
                  <th>{t('accounts.product')}</th>
                  <th>{t('accounts.environment')}</th>
                  <th className="num">{t('accounts.amount')}</th>
                  <th>{t('accounts.occurredAt')}</th>
                  <th>{t('accounts.refunds')}</th>
                  <th>{t('common.actions')}</th>
                </tr>
              </thead>
              <tbody>
                {data.purchases.map((p) => (
                  <tr key={p.id}>
                    <td><Ltr mono>{p.external_ref}</Ltr></td>
                    <td><Ltr mono>{p.product_sku}</Ltr></td>
                    <td><Badge tone={p.environment === 'production' ? 'accent' : undefined}>{t(`accounts.env_${p.environment}`)}</Badge></td>
                    <td className="num">{money(p.amount_minor, p.currency)}</td>
                    <td className="nowrap">{date(p.occurred_at)}</td>
                    <td className="small">{p.refunds.map((r) => money(r.amount_minor, p.currency)).join('، ') || '—'}</td>
                    <td>
                      {can('purchases.record') && (
                        <button className="btn btn-sm" onClick={() => setRefund(p)}>
                          {t('accounts.refund')}
                        </button>
                      )}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>

      {can('pairs.read') && (
        <section className="card" aria-labelledby="pairs-h">
          <h2 id="pairs-h">{t('accounts.pairs')}</h2>
          {data.device_pairs.length === 0 ? <Empty /> : (
            <ul>
              {data.device_pairs.map((p) => (
                <li key={p.id}>
                  <Ltr>{p.gateway_os} / {p.gateway_app_version}</Ltr> ↔ <Ltr>{p.companion_os} / {p.companion_app_version}</Ltr> — {t(`pairs.${p.compatibility}`)}
                  {p.released_at && <> · {t('pairs.released')}</>}
                </li>
              ))}
            </ul>
          )}
        </section>
      )}

      <GrantDialog open={grantOpen} accountId={id} unlimited={can('entitlements.adjust_unlim')} onClose={() => setGrantOpen(false)} onDone={() => { setGrantOpen(false); reload() }} />
      <SaleDialog open={saleOpen} accountId={id} onClose={() => setSaleOpen(false)} onDone={() => { setSaleOpen(false); reload() }} />
      <ConfirmWithReason
        open={revoke !== null}
        title={t('accounts.revoke')}
        danger
        onClose={() => setRevoke(null)}
        onConfirm={async (reason) => {
          const r = await run(() => api('POST', `/v1/admin/grants/${revoke}/revoke`, { reason }, { idempotent: true }), t('common.done'))
          if (r) { setRevoke(null); reload() }
        }}
      />
      <RefundDialog purchase={refund} onClose={() => setRefund(null)} onDone={() => { setRefund(null); reload() }} />
      <ConfirmWithReason
        open={status !== null}
        title={status === 'ACTIVE' ? t('accounts.markActive') : t('accounts.markDeletion')}
        onClose={() => setStatus(null)}
        onConfirm={async (reason) => {
          const r = await run(() => api('POST', `/v1/admin/accounts/${id}/status`, { status, reason }), t('common.done'))
          if (r) { setStatus(null); reload() }
        }}
      />
    </Guard>
  )
}

function GrantDialog({ open, accountId, unlimited, onClose, onDone }: { open: boolean; accountId: string; unlimited: boolean; onClose: () => void; onDone: () => void }) {
  const { t, locale } = useI18n()
  const { busy, run } = useAction()
  const products = useLoad<{ items: Product[] }>(open ? '/v1/admin/products' : null)
  const [days, setDays] = useState('14')
  const [forever, setForever] = useState(false)
  const [product, setProduct] = useState('')
  const [reason, setReason] = useState('')
  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    const body = { days: forever ? undefined : Number(toLatinDigits(days)), product_id: product || undefined, reason }
    const r = await run(() => api('POST', `/v1/admin/accounts/${accountId}/grants`, body, { idempotent: true }), t('common.done'))
    if (r) onDone()
  }
  return (
    <Modal open={open} title={t('accounts.grant')} onClose={onClose}>
      <form className="form" onSubmit={submit}>
        <Notice>{t('accounts.grantNote')}</Notice>
        <SelectField
          label={t('accounts.product')}
          value={product}
          onChange={setProduct}
          options={[{ value: '', label: t('common.none') }, ...(products.data?.items ?? []).map((p) => ({ value: p.id, label: locale === 'fa' ? p.name_fa : p.name_en }))]}
        />
        {!forever && <TextField label={t('accounts.grantDays')} value={days} onChange={setDays} inputMode="numeric" dir="ltr" required name="days" />}
        {unlimited && (
          <label className="check">
            <input type="checkbox" checked={forever} onChange={(e) => setForever(e.target.checked)} /> {t('accounts.grantUnlimited')}
          </label>
        )}
        <ReasonField value={reason} onChange={setReason} />
        <div className="row">
          <span className="spacer" />
          <button type="button" className="btn" onClick={onClose}>{t('common.cancel')}</button>
          <button className="btn btn-primary" disabled={busy}>{t('common.confirm')}</button>
        </div>
      </form>
    </Modal>
  )
}

function SaleDialog({ open, accountId, onClose, onDone }: { open: boolean; accountId: string; onClose: () => void; onDone: () => void }) {
  const { t, locale } = useI18n()
  const { busy, run } = useAction()
  const products = useLoad<{ items: Product[] }>(open ? '/v1/admin/products' : null)
  const [product, setProduct] = useState('')
  const [env, setEnv] = useState('sandbox')
  const [ref, setRef] = useState('')
  const [amount, setAmount] = useState('')
  const [currency, setCurrency] = useState('IRR')
  const [reason, setReason] = useState('')
  const minor = parseMoney(amount, currency)
  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    const body = { product_id: product, environment: env, external_ref: ref.trim(), amount_minor: minor, currency, occurred_at: new Date().toISOString(), reason }
    const r = await run(() => api('POST', `/v1/admin/accounts/${accountId}/purchases`, body, { idempotent: true }), t('common.done'))
    if (r) onDone()
  }
  return (
    <Modal open={open} title={t('accounts.recordSale')} onClose={onClose}>
      <form className="form" onSubmit={submit}>
        <Notice kind="warn">{t('accounts.saleNote')}</Notice>
        <SelectField
          label={t('accounts.product')}
          value={product}
          onChange={setProduct}
          options={[{ value: '', label: '—' }, ...(products.data?.items ?? []).filter((p) => p.active).map((p) => ({ value: p.id, label: locale === 'fa' ? p.name_fa : p.name_en }))]}
        />
        <SelectField label={t('accounts.environment')} value={env} onChange={setEnv} options={[{ value: 'sandbox', label: t('accounts.env_sandbox') }, { value: 'production', label: t('accounts.env_production') }]} />
        <TextField label={t('accounts.externalRef')} value={ref} onChange={setRef} dir="ltr" required name="external_ref" />
        <div className="form-row">
          <TextField label={t('accounts.amount')} value={amount} onChange={setAmount} inputMode="decimal" dir="ltr" required name="amount" />
          <TextField label={t('accounts.currency')} value={currency} onChange={(v) => setCurrency(v.toUpperCase())} dir="ltr" required name="currency" maxLength={3} />
        </div>
        <ReasonField value={reason} onChange={setReason} />
        <div className="row">
          <span className="spacer" />
          <button type="button" className="btn" onClick={onClose}>{t('common.cancel')}</button>
          <button className="btn btn-primary" disabled={busy || !product || minor === null}>{t('common.confirm')}</button>
        </div>
      </form>
    </Modal>
  )
}

function RefundDialog({ purchase, onClose, onDone }: { purchase: Purchase | null; onClose: () => void; onDone: () => void }) {
  const { t } = useI18n()
  const { busy, run } = useAction()
  const [amount, setAmount] = useState('')
  const [ref, setRef] = useState('')
  const [reason, setReason] = useState('')
  if (!purchase) return null
  const minor = parseMoney(amount, purchase.currency)
  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    const body = { amount_minor: minor, external_ref: ref.trim(), occurred_at: new Date().toISOString(), reason }
    const r = await run(() => api('POST', `/v1/admin/purchases/${purchase.id}/refunds`, body, { idempotent: true }), t('common.done'))
    if (r) onDone()
  }
  return (
    <Modal open title={t('accounts.refund')} onClose={onClose}>
      <form className="form" onSubmit={submit}>
        <TextField label={`${t('accounts.refundAmount')} (${purchase.currency})`} value={amount} onChange={setAmount} inputMode="decimal" dir="ltr" required name="refund_amount" />
        <TextField label={t('accounts.externalRef')} value={ref} onChange={setRef} dir="ltr" required name="refund_ref" />
        <ReasonField value={reason} onChange={setReason} />
        <div className="row">
          <span className="spacer" />
          <button type="button" className="btn" onClick={onClose}>{t('common.cancel')}</button>
          <button className="btn btn-primary" disabled={busy || minor === null}>{t('common.confirm')}</button>
        </div>
      </form>
    </Modal>
  )
}

function AccountWallet({ accountId }: { accountId: string }) {
  const { t } = useI18n()
  const { can } = useSession()
  const [open, setOpen] = useState(false)
  const { data, error, reload } = useLoad<{ wallet: Wallet; entries: { items: WalletEntry[] } }>(`/v1/admin/accounts/${accountId}/wallet`)
  return (
    <section className="card" aria-labelledby="wal-h">
      <div className="page-head">
        <h2 id="wal-h">{t('wallet.title')}</h2>
        {can('wallets.manage') && <button className="btn btn-sm btn-primary" onClick={() => setOpen(true)}>{t('wallet.adjust')}</button>}
      </div>
      {error ? <ErrorBox error={error} onRetry={reload} /> : null}
      {data && (
        <>
          <WalletStats wallet={data.wallet} />
          <WalletEntries entries={data.entries.items} currency={data.wallet.currency} showAuthor />
          <AdjustWallet target={{ account_id: accountId }} currency={data.wallet.currency} open={open} onClose={() => setOpen(false)} onDone={reload} />
        </>
      )}
    </section>
  )
}
