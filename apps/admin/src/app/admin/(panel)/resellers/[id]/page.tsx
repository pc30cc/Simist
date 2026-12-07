'use client'

import { use, useState } from 'react'
import { api, qs } from '@/lib/api'
import { parseMoney } from '@/lib/format'
import { useI18n } from '@/components/providers'
import { useSession } from '@/components/session'
import { Guard } from '@/components/shell'
import { Badge, ConfirmWithReason, CurrencySelect, Empty, ErrorBox, Loading, Ltr, Modal, Pager, ReasonField, Stat, TextField, useAction, useLoad } from '@/components/ui'
import { InviteLinkBox, resellerTone, type Reseller } from '@/components/domain'
import { AdjustWallet, WalletEntries, WalletList, codeTone, topupTone, type Code, type CodeCounts, type Topup, type Wallet, type WalletEntry } from '@/components/wallet'

interface Detail extends Reseller {
  staff: { id: string; email: string; display_name: string; role: string; status: string; mfa_enabled: boolean }[]
}
interface WalletInfo { wallet: Wallet; wallets: Wallet[]; codes: CodeCounts; entries: { items: WalletEntry[] }; topups: Topup[] }

export default function ResellerPage({ params }: { params: Promise<{ id: string }> }) {
  const { id } = use(params)
  const { t } = useI18n()
  const { can } = useSession()
  const { data, error, loading, reload } = useLoad<Detail>(`/v1/admin/resellers/${id}`)
  const w = useLoad<WalletInfo>(`/v1/admin/resellers/${id}/wallet`)
  const { run } = useAction()
  const [status, setStatus] = useState<string | null>(null)
  const [addUser, setAddUser] = useState(false)
  const [limit, setLimit] = useState<string | null>(null)
  const [limitCur, setLimitCur] = useState('IRT')
  const [adjust, setAdjust] = useState(false)
  if (loading && !data) return <Loading />
  if (error) return <ErrorBox error={error} onRetry={reload} />
  if (!data) return null
  const write = can('resellers.write') && data.status !== 'CLOSED'
  const hasUser = data.staff.some((u) => u.status !== 'DISABLED')
  const wallet = w.data?.wallet
  return (
    <Guard perm="resellers.read">
      <div className="page-head">
        <div>
          <h1>{data.display_name}</h1>
          <p className="muted small">{data.legal_name} · {data.city || '—'}</p>
        </div>
        <div className="row">
          <Badge tone={resellerTone(data.status)}>{t(`resellers.st_${data.status}`)}</Badge>
          {write && data.status === 'ACTIVE' && <button className="btn btn-sm" onClick={() => setStatus('SUSPENDED')}>{t('resellers.suspend')}</button>}
          {write && data.status === 'SUSPENDED' && <button className="btn btn-sm" onClick={() => setStatus('ACTIVE')}>{t('resellers.activate')}</button>}
          {write && <button className="btn btn-sm btn-danger" onClick={() => setStatus('CLOSED')}>{t('resellers.close')}</button>}
        </div>
      </div>
      <section className="card" aria-labelledby="w-h">
        <div className="page-head">
          <h2 id="w-h">{t('wallet.title')}</h2>
          <div className="row">
            {write && wallet && <button className="btn btn-sm" onClick={() => { setLimitCur('IRT'); setLimit('') }}>{t('wallet.setLimit')}</button>}
            {can('wallets.manage') && <button className="btn btn-sm btn-primary" onClick={() => setAdjust(true)}>{t('wallet.adjust')}</button>}
          </div>
        </div>
        {w.error ? <ErrorBox error={w.error} onRetry={w.reload} /> : null}
        {w.data && (
          <>
            <WalletList wallets={w.data.wallets} fallback={w.data.wallet} showCredit />
            <div className="grid">
              <Stat label={t('codes.st_AVAILABLE')} value={w.data.codes.available} />
              <Stat label={t('codes.st_REDEEMED')} value={w.data.codes.redeemed} />
              <Stat label={t('codes.st_EXPIRED')} value={w.data.codes.expired} />
              <Stat label={t('codes.st_REFUNDED')} value={w.data.codes.refunded} />
            </div>
          </>
        )}
      </section>
      {w.data && w.data.topups.length > 0 && <TopupList items={w.data.topups} />}
      <section className="card" aria-labelledby="e-h">
        <h2 id="e-h">{t('wallet.entries')}</h2>
        {w.data && <WalletEntries entries={w.data.entries.items} showAuthor />}
      </section>
      <CodesCard id={id} onChange={w.reload} />
      <section className="card">
        <dl className="kv">
          <dt>{t('resellers.contactEmail')}</dt><dd><Ltr>{data.contact_email || '—'}</Ltr></dd>
          <dt>{t('resellers.notes')}</dt><dd>{data.notes || '—'}</dd>
        </dl>
      </section>
      <section className="card" aria-labelledby="users-h">
        <div className="page-head"><h2 id="users-h">{t('resellers.users')}</h2>{write && !hasUser && <button className="btn btn-sm btn-primary" onClick={() => setAddUser(true)}>{t('resellers.addUser')}</button>}</div>
        {data.staff.length === 0 ? <Empty /> : (
          <ul>{data.staff.map((u) => <li key={u.id}>{u.display_name} · <Ltr>{u.email}</Ltr> · {t(`staff.st_${u.status}`)}</li>)}</ul>
        )}
      </section>
      <ConfirmWithReason
        open={status !== null}
        title={status ? t(`resellers.st_${status}`) : ''}
        danger={status === 'CLOSED'}
        onClose={() => setStatus(null)}
        onConfirm={async (reason) => { if (await run(() => api('PATCH', `/v1/admin/resellers/${id}`, { status, reason }), t('common.done'))) { setStatus(null); reload() } }}
      />
      {wallet && (
        <ConfirmWithReason
          open={limit !== null}
          title={t('wallet.setLimit')}
          note={t('wallet.limitHint')}
          extra={<>
            <CurrencySelect value={limitCur} onChange={setLimitCur} />
            <TextField label={`${t('wallet.creditLimit')} (${t(`currency.${limitCur}`)})`} value={limit ?? ''} onChange={setLimit} inputMode="decimal" dir="ltr" name="credit_limit" />
          </>}
          onClose={() => setLimit(null)}
          onConfirm={async (reason) => {
            const v = (limit ?? '').trim() === '' || (limit ?? '').trim() === '0' ? 0 : parseMoney(limit ?? '', limitCur)
            if (v === null) return
            if (await run(() => api('POST', `/v1/admin/resellers/${id}/credit-limit`, { currency: limitCur, credit_limit_minor: v, reason }), t('wallet.limitSaved'))) {
              setLimit(null)
              w.reload()
            }
          }}
        />
      )}
      {wallet && <AdjustWallet target={{ reseller_id: id }} currency={wallet.currency} open={adjust} onClose={() => setAdjust(false)} onDone={w.reload} />}
      <AddUser open={addUser} id={id} onClose={() => setAddUser(false)} onDone={reload} />
    </Guard>
  )
}

function TopupList({ items }: { items: Topup[] }) {
  const { t, money, date } = useI18n()
  return (
    <section className="card" aria-labelledby="tp-h">
      <h2 id="tp-h">{t('wallet.topups')}</h2>
      <div className="table-wrap">
        <table>
          <thead><tr><th>{t('common.createdAt')}</th><th className="num">{t('wallet.amount')}</th><th>{t('wallet.reference')}</th><th>{t('common.status')}</th></tr></thead>
          <tbody>
            {items.slice(0, 10).map((r) => (
              <tr key={r.id}>
                <td className="nowrap">{date(r.requested_at)}</td>
                <td className="num">{money(r.amount_minor, r.currency)}</td>
                <td><bdi dir="ltr">{r.reference}</bdi></td>
                <td><Badge tone={topupTone(r.status)}>{t(`wallet.st_${r.status}`)}</Badge></td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </section>
  )
}

function CodesCard({ id, onChange }: { id: string; onChange: () => void }) {
  const { t, date, locale, money } = useI18n()
  const { can } = useSession()
  const { run } = useAction()
  const [status, setStatus] = useState('AVAILABLE')
  const [offset, setOffset] = useState(0)
  const [sel, setSel] = useState<string[]>([])
  const [confirm, setConfirm] = useState(false)
  const { data, reload } = useLoad<{ items: Code[]; total: number; limit: number; offset: number }>(`/v1/admin/resellers/${id}/codes${qs({ status, offset, limit: 50 })}`)
  const refundable = can('wallets.manage') && (status === 'AVAILABLE' || status === 'EXPIRED')
  const toggle = (cid: string) => setSel((s) => (s.includes(cid) ? s.filter((x) => x !== cid) : [...s, cid]))
  return (
    <section className="card" aria-labelledby="c-h">
      <div className="page-head">
        <h2 id="c-h">{t('codes.title')}</h2>
        <div className="row">
          <select aria-label={t('codes.status')} value={status} onChange={(e) => { setStatus(e.target.value); setOffset(0); setSel([]) }}>
            {['AVAILABLE', 'REDEEMED', 'EXPIRED', 'REFUNDED'].map((s) => <option key={s} value={s}>{t(`codes.st_${s}`)}</option>)}
          </select>
          {refundable && <button className="btn btn-sm btn-danger" disabled={sel.length === 0} onClick={() => setConfirm(true)}>{t('codes.refund')}</button>}
        </div>
      </div>
      {data && (data.items.length === 0 ? <Empty /> : (
        <div className="table-wrap">
          <table>
            <thead><tr>{refundable && <th><span className="sr-only">{t('codes.select')}</span></th>}<th>{t('codes.code')}</th><th>{t('codes.product')}</th><th>{t('codes.status')}</th><th>{t('codes.expires')}</th><th>{t('codes.customer')}</th><th className="num">{t('packages.perCode')}</th><th>{t('codes.source')}</th></tr></thead>
            <tbody>
              {data.items.map((c) => (
                <tr key={c.id}>
                  {refundable && <td><input type="checkbox" aria-label={`${t('codes.select')} ${c.last4}`} checked={sel.includes(c.id)} onChange={() => toggle(c.id)} /></td>}
                  <td><bdi dir="ltr" className="mono">••••-••••-{c.last4}</bdi></td>
                  <td>{locale === 'fa' ? c.product_name_fa : c.product_name_en}</td>
                  <td><Badge tone={codeTone(c.status)}>{t(`codes.st_${c.status}`)}</Badge></td>
                  <td className="nowrap">{date(c.expires_at, false)}</td>
                  <td><bdi dir="ltr">{c.customer ?? '—'}</bdi></td>
                  <td className="num">{money(c.unit_price_minor, c.currency)}</td>
                  <td>{t(`codes.source_${c.order_source}`)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ))}
      {data && <Pager total={data.total} limit={data.limit} offset={data.offset} onOffset={setOffset} />}
      <ConfirmWithReason
        open={confirm}
        title={t('codes.refundTitle', { n: sel.length })}
        note={t('codes.refundNote')}
        danger
        onClose={() => setConfirm(false)}
        onConfirm={async (reason) => {
          if (await run(() => api('POST', `/v1/admin/resellers/${id}/codes/refund`, { code_ids: sel, reason }, { idempotent: true }), t('codes.refunded'))) {
            setConfirm(false)
            setSel([])
            reload()
            onChange()
          }
        }}
      />
    </section>
  )
}

function AddUser({ open, id, onClose, onDone }: { open: boolean; id: string; onClose: () => void; onDone: () => void }) {
  const { t } = useI18n()
  const { busy, run } = useAction()
  const [email, setEmail] = useState('')
  const [name, setName] = useState('')
  const [reason, setReason] = useState('')
  const [link, setLink] = useState('')
  const close = () => { setLink(''); setEmail(''); setName(''); setReason(''); onClose() }
  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    const r = await run(() => api<{ invite_url: string }>('POST', `/v1/admin/resellers/${id}/staff`, { email, display_name: name, role: 'reseller_owner', reason }), t('common.done'))
    if (r) { setLink(r.invite_url); onDone() }
  }
  return (
    <Modal open={open} title={t('resellers.addUser')} onClose={close}>
      {link ? (<><InviteLinkBox url={link} /><button className="btn" onClick={close}>{t('common.close')}</button></>) : (
        <form className="form" onSubmit={submit}>
          <TextField label={t('common.email')} type="email" value={email} onChange={setEmail} dir="ltr" required name="email" />
          <TextField label={t('common.name')} value={name} onChange={setName} required name="display_name" />
          <ReasonField value={reason} onChange={setReason} />
          <div className="row"><span className="spacer" /><button type="button" className="btn" onClick={close}>{t('common.cancel')}</button><button className="btn btn-primary" disabled={busy}>{t('common.create')}</button></div>
        </form>
      )}
    </Modal>
  )
}
