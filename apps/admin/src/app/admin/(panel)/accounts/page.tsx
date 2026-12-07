'use client'

import Link from 'next/link'
import { useState } from 'react'
import { api, qs } from '@/lib/api'
import { useI18n } from '@/components/providers'
import { useSession } from '@/components/session'
import { Guard } from '@/components/shell'
import type { Account } from '@/components/domain'
import { Badge, Empty, ErrorBox, Loading, Ltr, Modal, Pager, ReasonField, SearchBox, SelectField, TextField, useAction, useLoad } from '@/components/ui'

interface List<T> {
  items: T[]
  total: number
  limit: number
  offset: number
}

export default function AccountsPage() {
  const { t, date } = useI18n()
  const { can } = useSession()
  const [q, setQ] = useState('')
  const [status, setStatus] = useState('')
  const [offset, setOffset] = useState(0)
  const [open, setOpen] = useState(false)
  const { data, error, loading, reload } = useLoad<List<Account>>(`/v1/admin/accounts${qs({ q, status, offset, limit: 25 })}`)
  return (
    <Guard perm="accounts.read">
      <div className="page-head">
        <h1>{t('accounts.title')}</h1>
        {can('accounts.write') && (
          <button className="btn btn-primary" onClick={() => setOpen(true)}>
            {t('accounts.new')}
          </button>
        )}
      </div>
      <div className="card row">
        <SearchBox onSearch={(v) => { setQ(v); setOffset(0) }} />
        <select aria-label={t('common.status')} value={status} onChange={(e) => { setStatus(e.target.value); setOffset(0) }}>
          <option value="">{t('common.all')}</option>
          {['ACTIVE', 'DELETION_REQUESTED', 'DELETED'].map((s) => (
            <option key={s} value={s}>
              {t(`accounts.status_${s}`)}
            </option>
          ))}
        </select>
      </div>
      {loading && <Loading />}
      {error ? <ErrorBox error={error} onRetry={reload} /> : null}
      {data && (data.items.length === 0 ? <Empty /> : (
        <div className="table-wrap">
          <table>
            <thead>
              <tr>
                <th>{t('common.email')}</th>
                <th>{t('common.status')}</th>
                <th>{t('accounts.entitled')}</th>
                <th>{t('accounts.attribution')}</th>
                <th>{t('common.createdAt')}</th>
              </tr>
            </thead>
            <tbody>
              {data.items.map((a) => (
                <tr key={a.id}>
                  <td>
                    <Link href={`/admin/accounts/${a.id}`}>
                      <Ltr>{a.email}</Ltr>
                    </Link>
                  </td>
                  <td>
                    <Badge tone={a.status === 'ACTIVE' ? 'ok' : 'warn'}>{t(`accounts.status_${a.status}`)}</Badge>
                  </td>
                  <td>{a.entitled ? <Badge tone="ok">{t('common.yes')}</Badge> : <Badge>{t('common.no')}</Badge>}</td>
                  <td>{a.attribution?.reseller_name ?? t('common.none')}</td>
                  <td className="nowrap">{date(a.created_at)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ))}
      {data && <Pager total={data.total} limit={data.limit} offset={data.offset} onOffset={setOffset} />}
      <NewAccount open={open} onClose={() => setOpen(false)} onDone={() => { setOpen(false); reload() }} />
    </Guard>
  )
}

function NewAccount({ open, onClose, onDone }: { open: boolean; onClose: () => void; onDone: () => void }) {
  const { t } = useI18n()
  const { busy, run } = useAction()
  const [email, setEmail] = useState('')
  const [code, setCode] = useState('')
  const [locale, setLocale] = useState('fa')
  const [reason, setReason] = useState('')
  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    const r = await run(() => api('POST', '/v1/admin/accounts', { email, referral_code: code, locale, reason }), t('common.done'))
    if (r) {
      setEmail('')
      setCode('')
      setReason('')
      onDone()
    }
  }
  return (
    <Modal open={open} title={t('accounts.new')} onClose={onClose}>
      <form className="form" onSubmit={submit}>
        <TextField label={t('common.email')} type="email" value={email} onChange={setEmail} dir="ltr" required name="email" />
        <TextField label={t('accounts.referralCode')} value={code} onChange={setCode} dir="ltr" name="referral_code" />
        <SelectField label={t('accounts.locale')} value={locale} onChange={setLocale} options={[{ value: 'fa', label: 'فارسی' }, { value: 'en', label: 'English' }]} />
        <ReasonField value={reason} onChange={setReason} />
        <div className="row">
          <span className="spacer" />
          <button type="button" className="btn" onClick={onClose}>
            {t('common.cancel')}
          </button>
          <button className="btn btn-primary" disabled={busy}>
            {t('common.create')}
          </button>
        </div>
      </form>
    </Modal>
  )
}
