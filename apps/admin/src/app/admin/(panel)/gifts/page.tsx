'use client'

import { useState } from 'react'
import { api, qs } from '@/lib/api'
import { parseMoney } from '@/lib/format'
import { useI18n, useToast } from '@/components/providers'
import { Guard } from '@/components/shell'
import { Empty, ErrorBox, Loading, Notice, ReasonField, SelectField, TextField, useAction, useLoad } from '@/components/ui'
import type { Account, Reseller } from '@/components/domain'

interface Gift {
  id: string
  target: string
  target_name: string
  kind: string
  amount_minor: number | null
  currency: string | null
  product_sku: string | null
  days: number | null
  code_count: number | null
  recipients: number
  reason: string
  created_by: string
  created_at: string
}
interface Product { id: string; sku: string; name_fa: string; name_en: string; active: boolean }

export default function GiftsPage() {
  const { t, money, num, date, locale } = useI18n()
  const list = useLoad<{ items: Gift[] }>('/v1/admin/gifts')
  const products = useLoad<{ items: Product[] }>('/v1/admin/products')
  const resellers = useLoad<{ items: Reseller[] }>(`/v1/admin/resellers${qs({ limit: 100 })}`)
  const toast = useToast()
  const { busy, run } = useAction()
  const [target, setTarget] = useState('customer')
  const [kind, setKind] = useState('credit')
  const [email, setEmail] = useState('')
  const [customer, setCustomer] = useState<Account | null>(null)
  const [lookup, setLookup] = useState('')
  const [reseller, setReseller] = useState('')
  const [amount, setAmount] = useState('')
  const [currency, setCurrency] = useState('IRR')
  const [product, setProduct] = useState('')
  const [days, setDays] = useState('7')
  const [count, setCount] = useState('1')
  const [reason, setReason] = useState('')
  const toCustomers = target === 'customer' || target === 'all_customers'
  const kinds = toCustomers ? ['credit', 'plan'] : ['credit', 'codes']
  const k = kinds.includes(kind) ? kind : 'credit'
  const minor = parseMoney(amount, currency)
  const find = async () => {
    setCustomer(null)
    const r = await run(() => api<{ items: Account[] }>('GET', `/v1/admin/accounts${qs({ q: email.trim(), limit: 5 })}`))
    const hit = r?.items.find((a) => a.email.toLowerCase() === email.trim().toLowerCase()) ?? null
    setCustomer(hit)
    setLookup(hit ? t('gifts.found', { who: hit.email }) : t('gifts.notFound'))
  }
  const ready =
    reason.trim().length >= 3 &&
    (target !== 'customer' || customer) &&
    (target !== 'reseller' || reseller) &&
    (k === 'credit' ? !!minor : !!product) &&
    (k !== 'plan' || Number(days) >= 1) &&
    (k !== 'codes' || (Number(count) >= 1 && Number(count) <= 100))
  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    const body: Record<string, unknown> = { target, kind: k, reason }
    if (target === 'customer') body.target_id = customer?.id
    if (target === 'reseller') body.target_id = reseller
    if (k === 'credit') Object.assign(body, { amount_minor: minor, currency })
    if (k === 'plan') Object.assign(body, { product_id: product, days: Number(days) })
    if (k === 'codes') Object.assign(body, { product_id: product, code_count: Number(count) })
    const r = await run(() => api<Gift>('POST', '/v1/admin/gifts', body, { idempotent: true }))
    if (r) {
      setReason('')
      setAmount('')
      list.reload()
      toast(t('gifts.sent', { n: num(r.recipients) }))
    }
  }
  const describe = (g: Gift) =>
    g.kind === 'credit' ? money(g.amount_minor ?? 0, g.currency ?? 'IRR') : g.kind === 'plan' ? `${g.product_sku} · ${t('common.days', { n: num(g.days ?? 0) })}` : `${num(g.code_count ?? 0)} × ${g.product_sku}`
  return (
    <Guard perm="gifts.send">
      <div className="page-head"><h1>{t('gifts.title')}</h1></div>
      <section className="card" aria-labelledby="send-h">
        <h2 id="send-h">{t('gifts.send')}</h2>
        <form className="form" onSubmit={submit}>
          <div className="form-row">
            <SelectField label={t('gifts.target')} value={target} onChange={setTarget} name="target"
              options={['customer', 'all_customers', 'reseller', 'all_resellers'].map((v) => ({ value: v, label: t(`gifts.target_${v}`) }))} />
            <SelectField label={t('gifts.kind')} value={k} onChange={setKind} name="kind" options={kinds.map((v) => ({ value: v, label: t(`gifts.kind_${v}`) }))} />
          </div>
          {target === 'customer' && (
            <div className="form-row">
              <TextField label={t('gifts.customerEmail')} type="email" value={email} onChange={(v) => { setEmail(v); setCustomer(null); setLookup('') }} dir="ltr" name="customer_email" />
              <div className="field"><span className="field-label">&nbsp;</span><button type="button" className="btn" disabled={busy || !email.includes('@')} onClick={find}>{t('gifts.find')}</button></div>
            </div>
          )}
          {lookup && target === 'customer' && <p className={customer ? 'small text-ok' : 'small text-danger'} role="status">{lookup}</p>}
          {target === 'reseller' && (
            <SelectField label={t('gifts.reseller')} value={reseller} onChange={setReseller} name="reseller"
              options={[{ value: '', label: '—' }, ...(resellers.data?.items ?? []).filter((r) => r.status === 'ACTIVE').map((r) => ({ value: r.id, label: r.display_name }))]} />
          )}
          {k === 'credit' && (
            <div className="form-row">
              <TextField label={`${t('wallet.amount')} (${currency})`} value={amount} onChange={setAmount} inputMode="decimal" dir="ltr" name="amount" />
              <TextField label={t('accounts.currency')} value={currency} onChange={(v) => setCurrency(v.toUpperCase())} dir="ltr" maxLength={3} name="currency" />
            </div>
          )}
          {k !== 'credit' && (
            <div className="form-row">
              <SelectField label={t('packages.product')} value={product} onChange={setProduct} name="product"
                options={[{ value: '', label: '—' }, ...(products.data?.items ?? []).filter((p) => p.active).map((p) => ({ value: p.id, label: locale === 'fa' ? p.name_fa : p.name_en }))]} />
              {k === 'plan' && <TextField label={t('gifts.days')} value={days} onChange={setDays} inputMode="numeric" dir="ltr" name="days" />}
              {k === 'codes' && <TextField label={t('gifts.codeCount')} value={count} onChange={setCount} inputMode="numeric" dir="ltr" name="code_count" />}
            </div>
          )}
          {!target.startsWith('customer') && !target.startsWith('reseller') && <Notice kind="warn">{t('gifts.confirmAll')}</Notice>}
          <ReasonField value={reason} onChange={setReason} />
          <div><button className="btn btn-primary" disabled={busy || !ready}>{t('gifts.send')}</button></div>
        </form>
      </section>
      <section className="card" aria-labelledby="hist-h">
        <h2 id="hist-h">{t('gifts.history')}</h2>
        {list.loading && !list.data && <Loading />}
        {list.error ? <ErrorBox error={list.error} onRetry={list.reload} /> : null}
        {list.data && (list.data.items.length === 0 ? <Empty /> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>{t('common.createdAt')}</th><th>{t('gifts.target')}</th><th>{t('gifts.what')}</th><th className="num">{t('gifts.recipients')}</th><th>{t('common.reason')}</th><th>{t('wallet.by')}</th></tr></thead>
              <tbody>
                {list.data.items.map((g) => (
                  <tr key={g.id}>
                    <td className="nowrap">{date(g.created_at)}</td>
                    <td>{t(`gifts.target_${g.target}`)}{g.target_name && <div className="small muted"><bdi>{g.target_name}</bdi></div>}</td>
                    <td>{t(`gifts.kind_${g.kind}`)}: <bdi>{describe(g)}</bdi></td>
                    <td className="num">{num(g.recipients)}</td>
                    <td className="small">{g.reason}</td>
                    <td className="small">{g.created_by}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        ))}
      </section>
    </Guard>
  )
}
