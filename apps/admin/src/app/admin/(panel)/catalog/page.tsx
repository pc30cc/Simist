'use client'

import { useState } from 'react'
import { api } from '@/lib/api'
import { formatBps, parseMoney, toLatinDigits } from '@/lib/format'
import { useI18n } from '@/components/providers'
import { useSession } from '@/components/session'
import { Guard } from '@/components/shell'
import { Badge, ConfirmWithReason, Empty, ErrorBox, Field, Loading, Ltr, Modal, Notice, ReasonField, SelectField, TextField, useAction, useLoad } from '@/components/ui'

interface Price { id: string; region: string; currency: string; amount_minor: number; status: string; updated_at: string }
interface Product { id: string; sku: string; name_fa: string; name_en: string; kind: string; duration_days: number | null; active: boolean; prices: Price[]; trial_days: number | null; trial_active: boolean | null }

function Plans() {
  const { t, num, money, locale } = useI18n()
  const { can } = useSession()
  const { data, error, loading, reload } = useLoad<{ items: Product[] }>('/v1/admin/products')
  const [newOpen, setNewOpen] = useState(false)
  const [priceFor, setPriceFor] = useState<Product | null>(null)
  const [toggle, setToggle] = useState<Product | null>(null)
  const [approve, setApprove] = useState<{ p: Product; pr: Price } | null>(null)
  const [history, setHistory] = useState<Product | null>(null)
  const [trial, setTrial] = useState<Product | null>(null)
  const { run } = useAction()
  const write = can('catalog.write')
  return (
    <>
      {write && <div className="row"><span className="spacer" /><button className="btn btn-primary" onClick={() => setNewOpen(true)}>{t('catalog.new')}</button></div>}
      {loading && <Loading />}
      {error ? <ErrorBox error={error} onRetry={reload} /> : null}
      {data && (data.items.length === 0 ? <Empty /> : (
        <div className="grid-2">
          {data.items.map((p) => (
            <section key={p.id} className="card" aria-label={p.sku}>
              <div className="page-head">
                <div>
                  <h2>{locale === 'fa' ? p.name_fa : p.name_en}</h2>
                  <p className="muted small"><Ltr mono>{p.sku}</Ltr> · {t(`catalog.kind_${p.kind}`)}{p.duration_days ? ` · ${t('common.days', { n: num(p.duration_days) })}` : ''}</p>
                </div>
                {p.active ? <Badge tone="ok">{t('catalog.active')}</Badge> : <Badge>{t('accounts.inactive')}</Badge>}
              </div>
              <h3 className="small">{t('catalog.prices')}</h3>
              {p.prices.length === 0 ? <Empty /> : (
                <ul className="stack">
                  {p.prices.map((pr) => (
                    <li key={pr.id} className="row">
                      <Ltr>{pr.region}</Ltr>: {money(pr.amount_minor, pr.currency)}
                      {pr.status === 'APPROVED' ? <Badge tone="ok">{t('pricing.approved')}</Badge> : <Badge tone="warn">{t('pricing.draft')}</Badge>}
                      {pr.status === 'DRAFT' && can('pricing.approve') && (
                        <button className="btn btn-sm" onClick={() => setApprove({ p, pr })}>{t('pricing.approve')}</button>
                      )}
                    </li>
                  ))}
                </ul>
              )}
              <p className="small muted">
                {p.trial_days && p.trial_active ? t('pricing.trial', { days: num(p.trial_days) }) : `${t('pricing.setTrial')}: ${t('common.none')}`}
              </p>
              <div className="row">
                <button className="btn btn-sm" onClick={() => setHistory(p)}>{t('pricing.history')}</button>
                {write && <button className="btn btn-sm" onClick={() => setPriceFor(p)}>{t('catalog.setPrice')}</button>}
                {write && <button className="btn btn-sm" onClick={() => setTrial(p)}>{t('pricing.setTrial')}</button>}
                {write && <button className="btn btn-sm" onClick={() => setToggle(p)}>{t('catalog.toggle')}</button>}
              </div>
            </section>
          ))}
        </div>
      ))}
      <NewProduct open={newOpen} onClose={() => setNewOpen(false)} onDone={() => { setNewOpen(false); reload() }} />
      <PriceDialog product={priceFor} onClose={() => setPriceFor(null)} onDone={() => { setPriceFor(null); reload() }} />
      <ConfirmWithReason
        open={toggle !== null}
        title={t('catalog.toggle')}
        onClose={() => setToggle(null)}
        onConfirm={async (reason) => {
          const r = await run(() => api('PATCH', `/v1/admin/products/${toggle!.id}`, { active: !toggle!.active, reason }), t('common.done'))
          if (r) { setToggle(null); reload() }
        }}
      />
      <ConfirmWithReason
        open={approve !== null}
        title={approve ? `${t('pricing.approve')} — ${approve.p.sku} ${approve.pr.region} ${money(approve.pr.amount_minor, approve.pr.currency)}` : ''}
        note={t('pricing.approveNote')}
        onClose={() => setApprove(null)}
        onConfirm={async (reason) => {
          const r = await run(() => api('POST', `/v1/admin/products/${approve!.p.id}/prices/approve`, { region: approve!.pr.region, currency: approve!.pr.currency, reason }), t('common.done'))
          if (r) { setApprove(null); reload() }
        }}
      />
      <HistoryDialog product={history} onClose={() => setHistory(null)} />
      <TrialDialog product={trial} onClose={() => setTrial(null)} onDone={() => { setTrial(null); reload() }} />
    </>
  )
}

export default function CatalogPage() {
  const { t } = useI18n()
  const [tab, setTab] = useState<'plans' | 'discounts'>('plans')
  return (
    <Guard perm="catalog.read">
      <div className="page-head"><h1>{t('catalog.title')}</h1></div>
      <Notice kind="warn">{t('catalog.noProvider')} {t('pricing.storeRules')}</Notice>
      <div className="tabs" role="tablist">
        <button role="tab" aria-selected={tab === 'plans'} onClick={() => setTab('plans')}>{t('pricing.plans')}</button>
        <button role="tab" aria-selected={tab === 'discounts'} onClick={() => setTab('discounts')}>{t('pricing.discounts')}</button>
      </div>
      {tab === 'plans' ? <Plans /> : <Discounts />}
    </Guard>
  )
}

function HistoryDialog({ product, onClose }: { product: Product | null; onClose: () => void }) {
  const { t, money, date } = useI18n()
  const h = useLoad<{ items: { id: number; region: string; currency: string; amount_minor: number; status: string; changed_by: string; reason: string; at: string }[] }>(
    product ? `/v1/admin/products/${product.id}/price-history` : null,
  )
  if (!product) return null
  return (
    <Modal open title={`${t('pricing.history')} — ${product.sku}`} onClose={onClose} actions={<button className="btn" onClick={onClose}>{t('common.close')}</button>}>
      {h.loading && <Loading />}
      {h.data && (h.data.items.length === 0 ? <Empty /> : (
        <ul className="stack">
          {h.data.items.map((x) => (
            <li key={x.id} className="small">
              {date(x.at)} · <Ltr>{x.region}</Ltr> · {money(x.amount_minor, x.currency)} · {x.status === 'APPROVED' ? t('pricing.approved') : t('pricing.draft')} · {x.changed_by} — {x.reason}
            </li>
          ))}
        </ul>
      ))}
    </Modal>
  )
}

function TrialDialog({ product, onClose, onDone }: { product: Product | null; onClose: () => void; onDone: () => void }) {
  const { t } = useI18n()
  const { busy, run } = useAction()
  const [days, setDays] = useState('7')
  const [active, setActive] = useState(true)
  const [reason, setReason] = useState('')
  if (!product) return null
  return (
    <Modal open title={`${t('pricing.setTrial')} — ${product.sku}`} onClose={onClose}>
      <form className="form" onSubmit={async (e) => {
        e.preventDefault()
        if (await run(() => api('PUT', `/v1/admin/products/${product.id}/trial`, { days: Number(toLatinDigits(days)), active, reason }), t('common.done'))) onDone()
      }}>
        <TextField label={t('pricing.trialDays')} value={days} onChange={setDays} inputMode="numeric" dir="ltr" required name="trial_days" />
        <label className="check"><input type="checkbox" checked={active} onChange={(e) => setActive(e.target.checked)} /> {t('pricing.trialActive')}</label>
        <ReasonField value={reason} onChange={setReason} />
        <div className="row"><span className="spacer" /><button type="button" className="btn" onClick={onClose}>{t('common.cancel')}</button><button className="btn btn-primary" disabled={busy}>{t('common.save')}</button></div>
      </form>
    </Modal>
  )
}

interface Discount {
  id: string
  code: string
  kind: string
  percent_bps: number | null
  amount_minor: number | null
  currency: string | null
  product_sku: string | null
  reseller_name: string | null
  valid_until: string | null
  max_redemptions: number | null
  redemptions: number
  active: boolean
}

function Discounts() {
  const { t, money, date, num, locale } = useI18n()
  const { can } = useSession()
  const { run } = useAction()
  const list = useLoad<{ items: Discount[] }>('/v1/admin/discount-codes')
  const [open, setOpen] = useState(false)
  const [off, setOff] = useState<Discount | null>(null)
  const write = can('catalog.write')
  return (
    <>
      {write && <div className="row"><span className="spacer" /><button className="btn btn-primary" onClick={() => setOpen(true)}>{t('pricing.newCode')}</button></div>}
      {list.loading && <Loading />}
      {list.error ? <ErrorBox error={list.error} onRetry={list.reload} /> : null}
      {list.data && (list.data.items.length === 0 ? <Empty /> : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>{t('pricing.code')}</th><th>{t('pricing.kind')}</th><th>{t('accounts.product')}</th><th>{t('commissions.reseller')}</th><th>{t('pricing.validUntil')}</th><th className="num">{t('pricing.redemptions')}</th><th>{t('common.status')}</th>{write && <th>{t('common.actions')}</th>}</tr></thead>
            <tbody>
              {list.data.items.map((d) => (
                <tr key={d.id}>
                  <td><Ltr mono>{d.code}</Ltr></td>
                  <td>{d.kind === 'percent' ? formatBps(d.percent_bps, locale) : money(d.amount_minor ?? 0, d.currency ?? 'IRR')}</td>
                  <td><Ltr mono>{d.product_sku ?? '—'}</Ltr></td>
                  <td>{d.reseller_name ?? '—'}</td>
                  <td className="nowrap">{d.valid_until ? date(d.valid_until, false) : '—'}</td>
                  <td className="num">{num(d.redemptions)}{d.max_redemptions ? ` / ${num(d.max_redemptions)}` : ''}</td>
                  <td>{d.active ? <Badge tone="ok">{t('catalog.active')}</Badge> : <Badge>{t('accounts.inactive')}</Badge>}</td>
                  {write && <td>{d.active && <button className="btn btn-sm btn-danger" onClick={() => setOff(d)}>{t('pricing.deactivate')}</button>}</td>}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ))}
      <NewDiscount open={open} onClose={() => setOpen(false)} onDone={() => { setOpen(false); list.reload() }} />
      <ConfirmWithReason
        open={off !== null}
        title={off ? `${t('pricing.deactivate')} — ${off.code}` : ''}
        danger
        onClose={() => setOff(null)}
        onConfirm={async (reason) => {
          if (await run(() => api('PATCH', `/v1/admin/discount-codes/${off!.id}`, { active: false, reason }), t('common.done'))) { setOff(null); list.reload() }
        }}
      />
    </>
  )
}

function NewDiscount({ open, onClose, onDone }: { open: boolean; onClose: () => void; onDone: () => void }) {
  const { t, locale } = useI18n()
  const { busy, run } = useAction()
  const products = useLoad<{ items: Product[] }>(open ? '/v1/admin/products' : null)
  const resellers = useLoad<{ items: { id: string; display_name: string }[] }>(open ? '/v1/admin/resellers?limit=100' : null)
  const [code, setCode] = useState('')
  const [kind, setKind] = useState('percent')
  const [pct, setPct] = useState('1000')
  const [amount, setAmount] = useState('')
  const [currency, setCurrency] = useState('IRR')
  const [product, setProduct] = useState('')
  const [reseller, setReseller] = useState('')
  const [until, setUntil] = useState('')
  const [max, setMax] = useState('')
  const [reason, setReason] = useState('')
  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    const body: Record<string, unknown> = { code: code.trim(), kind, reason, product_id: product || undefined, reseller_id: reseller || undefined }
    if (kind === 'percent') body.percent_bps = Number(toLatinDigits(pct))
    else { body.amount_minor = parseMoney(amount, currency); body.currency = currency }
    if (until) body.valid_until = new Date(until + 'T23:59:59Z').toISOString()
    if (max.trim()) body.max_redemptions = Number(toLatinDigits(max))
    if (await run(() => api('POST', '/v1/admin/discount-codes', body), t('common.done'))) onDone()
  }
  return (
    <Modal open={open} title={t('pricing.newCode')} onClose={onClose}>
      <form className="form" onSubmit={submit}>
        <TextField label={t('pricing.code')} value={code} onChange={(v) => setCode(v.toUpperCase())} dir="ltr" required name="code" maxLength={24} />
        <SelectField label={t('pricing.kind')} value={kind} onChange={setKind} options={['percent', 'amount'].map((k) => ({ value: k, label: t(`pricing.kind_${k}`) }))} />
        {kind === 'percent' ? (
          <TextField label={t('pricing.percent')} value={pct} onChange={setPct} inputMode="numeric" dir="ltr" required name="percent_bps" />
        ) : (
          <div className="form-row">
            <TextField label={t('pricing.amount')} value={amount} onChange={setAmount} inputMode="decimal" dir="ltr" required name="amount" />
            <TextField label={t('accounts.currency')} value={currency} onChange={(v) => setCurrency(v.toUpperCase())} dir="ltr" required name="currency" maxLength={3} />
          </div>
        )}
        <SelectField label={t('pricing.product')} value={product} onChange={setProduct} options={[{ value: '', label: t('common.all') }, ...(products.data?.items ?? []).map((p) => ({ value: p.id, label: locale === 'fa' ? p.name_fa : p.name_en }))]} />
        <SelectField label={t('pricing.reseller')} value={reseller} onChange={setReseller} options={[{ value: '', label: t('common.none') }, ...(resellers.data?.items ?? []).map((r) => ({ value: r.id, label: r.display_name }))]} />
        <div className="form-row">
          <Field label={t('pricing.validUntil')}>{(id) => <input id={id} type="date" dir="ltr" value={until} onChange={(e) => setUntil(e.target.value)} />}</Field>
          <TextField label={t('pricing.maxRedemptions')} value={max} onChange={setMax} inputMode="numeric" dir="ltr" name="max_redemptions" />
        </div>
        <ReasonField value={reason} onChange={setReason} />
        <div className="row"><span className="spacer" /><button type="button" className="btn" onClick={onClose}>{t('common.cancel')}</button><button className="btn btn-primary" disabled={busy}>{t('common.create')}</button></div>
      </form>
    </Modal>
  )
}

function NewProduct({ open, onClose, onDone }: { open: boolean; onClose: () => void; onDone: () => void }) {
  const { t } = useI18n()
  const { busy, run } = useAction()
  const [sku, setSku] = useState('')
  const [fa, setFa] = useState('')
  const [en, setEn] = useState('')
  const [kind, setKind] = useState('subscription')
  const [days, setDays] = useState('30')
  const [reason, setReason] = useState('')
  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    const body = { sku, name_fa: fa, name_en: en, kind, duration_days: kind === 'lifetime' ? undefined : Number(toLatinDigits(days)), reason }
    if (await run(() => api('POST', '/v1/admin/products', body), t('common.done'))) onDone()
  }
  return (
    <Modal open={open} title={t('catalog.new')} onClose={onClose}>
      <form className="form" onSubmit={submit}>
        <TextField label={t('catalog.sku')} value={sku} onChange={setSku} dir="ltr" required name="sku" />
        <TextField label={t('catalog.nameFa')} value={fa} onChange={setFa} required name="name_fa" />
        <TextField label={t('catalog.nameEn')} value={en} onChange={setEn} dir="ltr" required name="name_en" />
        <SelectField label={t('catalog.kind')} value={kind} onChange={setKind} options={['subscription', 'term_pass', 'lifetime'].map((k) => ({ value: k, label: t(`catalog.kind_${k}`) }))} />
        {kind !== 'lifetime' && <TextField label={t('catalog.duration')} value={days} onChange={setDays} inputMode="numeric" dir="ltr" required name="duration" />}
        <ReasonField value={reason} onChange={setReason} />
        <div className="row"><span className="spacer" /><button type="button" className="btn" onClick={onClose}>{t('common.cancel')}</button><button className="btn btn-primary" disabled={busy}>{t('common.create')}</button></div>
      </form>
    </Modal>
  )
}

function PriceDialog({ product, onClose, onDone }: { product: Product | null; onClose: () => void; onDone: () => void }) {
  const { t } = useI18n()
  const { busy, run } = useAction()
  const [region, setRegion] = useState('IR')
  const [currency, setCurrency] = useState('IRR')
  const [amount, setAmount] = useState('')
  const [reason, setReason] = useState('')
  if (!product) return null
  const minor = parseMoney(amount, currency)
  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    if (await run(() => api('PUT', `/v1/admin/products/${product.id}/prices`, { region, currency, amount_minor: minor, reason }), t('common.done'))) onDone()
  }
  return (
    <Modal open title={`${t('catalog.setPrice')} — ${product.sku}`} onClose={onClose}>
      <form className="form" onSubmit={submit}>
        <div className="form-row">
          <TextField label={t('catalog.region')} value={region} onChange={(v) => setRegion(v.toUpperCase())} dir="ltr" required name="region" maxLength={2} />
          <TextField label={t('accounts.currency')} value={currency} onChange={(v) => setCurrency(v.toUpperCase())} dir="ltr" required name="currency" maxLength={3} />
        </div>
        <TextField label={t('accounts.amount')} value={amount} onChange={setAmount} inputMode="decimal" dir="ltr" required name="amount" />
        <ReasonField value={reason} onChange={setReason} />
        <div className="row"><span className="spacer" /><button type="button" className="btn" onClick={onClose}>{t('common.cancel')}</button><button className="btn btn-primary" disabled={busy || minor === null}>{t('common.save')}</button></div>
      </form>
    </Modal>
  )
}
