'use client'

import { useState } from 'react'
import { api } from '@/lib/api'
import { parseMoney, toLatinDigits } from '@/lib/format'
import { useI18n } from '@/components/providers'
import { useSession } from '@/components/session'
import { Guard } from '@/components/shell'
import { Badge, ConfirmWithReason, Empty, ErrorBox, Loading, Ltr, Modal, Notice, ReasonField, SelectField, TextField, useAction, useLoad } from '@/components/ui'

interface Price { id: string; region: string; currency: string; amount_minor: number; status: string }
interface Product { id: string; sku: string; name_fa: string; name_en: string; kind: string; duration_days: number | null; active: boolean; prices: Price[] }

export default function CatalogPage() {
  const { t, num, money, locale } = useI18n()
  const { can } = useSession()
  const { data, error, loading, reload } = useLoad<{ items: Product[] }>('/v1/admin/products')
  const [newOpen, setNewOpen] = useState(false)
  const [priceFor, setPriceFor] = useState<Product | null>(null)
  const [toggle, setToggle] = useState<Product | null>(null)
  const { run } = useAction()
  const write = can('catalog.write')
  return (
    <Guard perm="catalog.read">
      <div className="page-head">
        <h1>{t('catalog.title')}</h1>
        {write && <button className="btn btn-primary" onClick={() => setNewOpen(true)}>{t('catalog.new')}</button>}
      </div>
      <Notice kind="warn">{t('catalog.noProvider')}</Notice>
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
                <ul>
                  {p.prices.map((pr) => (
                    <li key={pr.id}><Ltr>{pr.region}</Ltr>: {money(pr.amount_minor, pr.currency)} <Badge>{t('catalog.draft')}</Badge></li>
                  ))}
                </ul>
              )}
              {write && (
                <div className="row">
                  <button className="btn btn-sm" onClick={() => setPriceFor(p)}>{t('catalog.setPrice')}</button>
                  <button className="btn btn-sm" onClick={() => setToggle(p)}>{t('catalog.toggle')}</button>
                </div>
              )}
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
    </Guard>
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
