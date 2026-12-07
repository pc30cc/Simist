'use client'

import { useState } from 'react'
import { api } from '@/lib/api'
import { parseMoney } from '@/lib/format'
import { useI18n } from '@/components/providers'
import { Guard } from '@/components/shell'
import { useSession } from '@/components/session'
import { Badge, Empty, ErrorBox, Loading, Modal, Notice, ReasonField, SelectField, TextField, useAction, useLoad } from '@/components/ui'
import type { Package } from '@/components/wallet'

interface Product { id: string; sku: string; name_fa: string; name_en: string; active: boolean }

export default function PackagesPage() {
  const { t, money, num, locale } = useI18n()
  const { can } = useSession()
  const { data, error, loading, reload } = useLoad<{ items: Package[] }>('/v1/admin/packages')
  const [edit, setEdit] = useState<Package | 'new' | null>(null)
  return (
    <Guard perm="catalog.read">
      <div className="page-head">
        <h1>{t('packages.title')}</h1>
        {can('catalog.write') && <button className="btn btn-primary" onClick={() => setEdit('new')}>{t('packages.create')}</button>}
      </div>
      <Notice>{t('packages.intro')}</Notice>
      {loading && !data && <Loading />}
      {error ? <ErrorBox error={error} onRetry={reload} /> : null}
      {data && (data.items.length === 0 ? <Empty /> : (
        <div className="table-wrap">
          <table>
            <thead>
              <tr><th>{t('common.name')}</th><th>{t('packages.product')}</th><th className="num">{t('packages.count')}</th><th className="num">{t('packages.price')}</th><th className="num">{t('packages.perCode')}</th><th>{t('common.status')}</th><th /></tr>
            </thead>
            <tbody>
              {data.items.map((p) => (
                <tr key={p.id}>
                  <td>{locale === 'fa' ? p.name_fa : p.name_en}</td>
                  <td>{locale === 'fa' ? p.product_name_fa : p.product_name_en}</td>
                  <td className="num">{num(p.code_count)}</td>
                  <td className="num">{money(p.price_minor, p.currency)}{p.price_usd_minor ? <div className="small muted">{money(p.price_usd_minor, 'USD')}</div> : null}</td>
                  <td className="num">{money(Math.floor(p.price_minor / p.code_count), p.currency)}</td>
                  <td>{p.active ? <Badge tone="ok">{t('packages.active')}</Badge> : <Badge>{t('packages.inactive')}</Badge>}</td>
                  <td>{can('catalog.write') && <button className="btn btn-sm" onClick={() => setEdit(p)}>{t('common.edit')}</button>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ))}
      {edit && <PackageForm pkg={edit === 'new' ? null : edit} onClose={() => setEdit(null)} onDone={reload} />}
    </Guard>
  )
}

function PackageForm({ pkg, onClose, onDone }: { pkg: Package | null; onClose: () => void; onDone: () => void }) {
  const { t, locale } = useI18n()
  const products = useLoad<{ items: Product[] }>('/v1/admin/products')
  const { busy, run } = useAction()
  const [nameFa, setNameFa] = useState(pkg?.name_fa ?? '')
  const [nameEn, setNameEn] = useState(pkg?.name_en ?? '')
  const [product, setProduct] = useState(pkg?.product_id ?? '')
  const [count, setCount] = useState(String(pkg?.code_count ?? 10))
  const [price, setPrice] = useState(pkg ? String(pkg.price_minor) : '')
  const [usd, setUsd] = useState(pkg?.price_usd_minor ? (pkg.price_usd_minor / 100).toFixed(2) : '')
  const [active, setActive] = useState(pkg?.active ?? true)
  const [reason, setReason] = useState('')
  const minor = parseMoney(price, 'IRT')
  const usdMinor = usd.trim() === '' ? 0 : parseMoney(usd, 'USD')
  const n = Number.parseInt(count, 10)
  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    const body = { name_fa: nameFa, name_en: nameEn, product_id: product, code_count: n, price_minor: minor, currency: 'IRT', price_usd_minor: usdMinor, active, reason }
    const ok = pkg ? await run(() => api('PATCH', `/v1/admin/packages/${pkg.id}`, body), t('packages.saved')) : await run(() => api('POST', '/v1/admin/packages', body), t('packages.saved'))
    if (ok) {
      onDone()
      onClose()
    }
  }
  const opts = (products.data?.items ?? []).filter((p) => p.active || p.id === product).map((p) => ({ value: p.id, label: `${locale === 'fa' ? p.name_fa : p.name_en} (${p.sku})` }))
  return (
    <Modal open title={pkg ? t('packages.edit') : t('packages.create')} onClose={onClose}>
      <form className="form" onSubmit={submit}>
        <div className="form-row">
          <TextField label={t('packages.nameFa')} value={nameFa} onChange={setNameFa} required maxLength={120} name="name_fa" />
          <TextField label={t('packages.nameEn')} value={nameEn} onChange={setNameEn} required maxLength={120} dir="ltr" name="name_en" />
        </div>
        <SelectField label={t('packages.product')} value={product} onChange={setProduct} options={[{ value: '', label: '—' }, ...opts]} name="product" />
        <div className="form-row">
          <TextField label={t('packages.count')} value={count} onChange={setCount} inputMode="numeric" dir="ltr" required name="code_count" />
          <TextField label={`${t('packages.price')} (${t('currency.IRT')})`} value={price} onChange={setPrice} inputMode="decimal" dir="ltr" required name="price" />
          <TextField label={t('currency.usdPrice')} value={usd} onChange={setUsd} inputMode="decimal" dir="ltr" name="price_usd" />
        </div>
        <label className="check"><input type="checkbox" checked={active} onChange={(e) => setActive(e.target.checked)} /> {t('packages.active')}</label>
        <ReasonField value={reason} onChange={setReason} />
        <div className="row">
          <button className="btn btn-primary" disabled={busy || !product || !minor || usdMinor === null || !(n >= 1 && n <= 500) || reason.trim().length < 3}>{t('common.save')}</button>
          <button type="button" className="btn" onClick={onClose}>{t('common.cancel')}</button>
        </div>
      </form>
    </Modal>
  )
}
