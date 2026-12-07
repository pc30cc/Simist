'use client'

import Link from 'next/link'
import { useState } from 'react'
import { api, qs } from '@/lib/api'
import { toLatinDigits } from '@/lib/format'
import { useI18n } from '@/components/providers'
import { useSession } from '@/components/session'
import { Guard } from '@/components/shell'
import { InviteLinkBox, resellerTone, type Reseller } from '@/components/domain'
import { Badge, Empty, ErrorBox, Loading, Ltr, Modal, Pager, ReasonField, SearchBox, TextField, useAction, useLoad } from '@/components/ui'

export default function ResellersPage() {
  const { t, num } = useI18n()
  const { can } = useSession()
  const [q, setQ] = useState('')
  const [offset, setOffset] = useState(0)
  const [open, setOpen] = useState(false)
  const { data, error, loading, reload } = useLoad<{ items: Reseller[]; total: number; limit: number; offset: number }>(`/v1/admin/resellers${qs({ q, offset })}`)
  return (
    <Guard perm="resellers.read">
      <div className="page-head">
        <h1>{t('resellers.title')}</h1>
        {can('resellers.write') && <button className="btn btn-primary" onClick={() => setOpen(true)}>{t('resellers.new')}</button>}
      </div>
      <div className="card"><SearchBox onSearch={(v) => { setQ(v); setOffset(0) }} /></div>
      {loading && <Loading />}
      {error ? <ErrorBox error={error} onRetry={reload} /> : null}
      {data && (data.items.length === 0 ? <Empty /> : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>{t('resellers.displayName')}</th><th>{t('resellers.city')}</th><th>{t('resellers.referralCode')}</th><th>{t('common.status')}</th><th className="num">{t('resellers.customers')}</th></tr></thead>
            <tbody>
              {data.items.map((r) => (
                <tr key={r.id}>
                  <td><Link href={`/admin/resellers/${r.id}`}>{r.display_name}</Link><div className="small muted">{r.legal_name}</div></td>
                  <td>{r.city || '—'}</td>
                  <td><Ltr mono>{r.referral_code}</Ltr></td>
                  <td><Badge tone={resellerTone(r.status)}>{t(`resellers.st_${r.status}`)}</Badge></td>
                  <td className="num">{num(r.attributed_accounts)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ))}
      {data && <Pager total={data.total} limit={data.limit} offset={data.offset} onOffset={setOffset} />}
      <NewReseller open={open} onClose={() => setOpen(false)} onDone={reload} />
    </Guard>
  )
}

function NewReseller({ open, onClose, onDone }: { open: boolean; onClose: () => void; onDone: () => void }) {
  const { t } = useI18n()
  const { busy, run } = useAction()
  const [f, setF] = useState({ legal_name: '', display_name: '', city: '', contact_email: '', rate: '', notes: '', owner_email: '', owner_name: '' })
  const [reason, setReason] = useState('')
  const [link, setLink] = useState('')
  const set = (k: keyof typeof f) => (v: string) => setF({ ...f, [k]: v })
  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    const rate = f.rate.trim() === '' ? null : Number(toLatinDigits(f.rate))
    const r = await run(() =>
      api<{ invite_url: string }>('POST', '/v1/admin/resellers', {
        legal_name: f.legal_name, display_name: f.display_name, city: f.city, contact_email: f.contact_email, notes: f.notes,
        commission_rate_bps: rate, owner: { email: f.owner_email, display_name: f.owner_name }, reason,
      }), t('common.done'))
    if (r) { setLink(r.invite_url); onDone() }
  }
  const close = () => { setLink(''); setReason(''); onClose() }
  return (
    <Modal open={open} title={t('resellers.new')} onClose={close}>
      {link ? (
        <>
          <InviteLinkBox url={link} />
          <button className="btn" onClick={close}>{t('common.close')}</button>
        </>
      ) : (
        <form className="form" onSubmit={submit}>
          <TextField label={t('resellers.legalName')} value={f.legal_name} onChange={set('legal_name')} required name="legal_name" />
          <div className="form-row">
            <TextField label={t('resellers.displayName')} value={f.display_name} onChange={set('display_name')} required name="display_name" />
            <TextField label={t('resellers.city')} value={f.city} onChange={set('city')} name="city" />
          </div>
          <TextField label={t('resellers.contactEmail')} type="email" value={f.contact_email} onChange={set('contact_email')} dir="ltr" name="contact_email" />
          <TextField label={t('resellers.rate')} hint={t('resellers.rateHint')} value={f.rate} onChange={set('rate')} inputMode="numeric" dir="ltr" name="rate" />
          <fieldset className="form"><legend>{t('resellers.owner')}</legend>
            <TextField label={t('resellers.ownerEmail')} type="email" value={f.owner_email} onChange={set('owner_email')} dir="ltr" required name="owner_email" />
            <TextField label={t('resellers.ownerName')} value={f.owner_name} onChange={set('owner_name')} required name="owner_name" />
          </fieldset>
          <TextField label={t('resellers.notes')} value={f.notes} onChange={set('notes')} multiline name="notes" />
          <ReasonField value={reason} onChange={setReason} />
          <div className="row"><span className="spacer" /><button type="button" className="btn" onClick={close}>{t('common.cancel')}</button><button className="btn btn-primary" disabled={busy}>{t('common.create')}</button></div>
        </form>
      )}
    </Modal>
  )
}
