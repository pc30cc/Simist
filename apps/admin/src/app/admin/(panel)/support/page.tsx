'use client'

import Link from 'next/link'
import { useState } from 'react'
import { useRouter } from 'next/navigation'
import { api, qs } from '@/lib/api'
import { useI18n } from '@/components/providers'
import { useSession } from '@/components/session'
import { Guard } from '@/components/shell'
import { caseCategories as categories, caseTone as statusTone, type Case } from '@/components/domain'
import { Badge, Empty, ErrorBox, Loading, Ltr, Modal, Notice, Pager, SearchBox, SelectField, TextField, useAction, useLoad } from '@/components/ui'

export default function SupportPage() {
  const { t, date, num } = useI18n()
  const { can } = useSession()
  const [q, setQ] = useState('')
  const [status, setStatus] = useState('')
  const [offset, setOffset] = useState(0)
  const [open, setOpen] = useState(false)
  const { data, error, loading, reload } = useLoad<{ items: Case[]; total: number; limit: number; offset: number }>(
    `/v1/admin/support/cases${qs({ q, status, offset })}`,
  )
  return (
    <Guard perm="support.read">
      <div className="page-head">
        <h1>{t('support.title')}</h1>
        {can('support.write') && <button className="btn btn-primary" onClick={() => setOpen(true)}>{t('support.new')}</button>}
      </div>
      <Notice>{t('support.flow')}</Notice>
      <div className="card row">
        <SearchBox onSearch={(v) => { setQ(v); setOffset(0) }} />
        <select aria-label={t('common.status')} value={status} onChange={(e) => { setStatus(e.target.value); setOffset(0) }}>
          <option value="">{t('common.all')}</option>
          {['OPEN', 'WAITING', 'RESOLVED', 'CLOSED'].map((s) => <option key={s} value={s}>{t(`support.st_${s}`)}</option>)}
        </select>
      </div>
      {loading && <Loading />}
      {error ? <ErrorBox error={error} onRetry={reload} /> : null}
      {data && (data.items.length === 0 ? <Empty /> : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>{t('support.number')}</th><th>{t('support.subject')}</th><th>{t('support.category')}</th><th>{t('common.status')}</th><th>{t('support.priority')}</th><th>{t('support.assignee')}</th><th>{t('common.updatedAt')}</th></tr></thead>
            <tbody>
              {data.items.map((c) => (
                <tr key={c.id}>
                  <td>{num(c.number)}</td>
                  <td><Link href={`/admin/support/${c.id}`}>{c.subject}</Link>{c.account_email && <div className="small muted"><Ltr>{c.account_email}</Ltr></div>}</td>
                  <td>{t(`support.cat_${c.category}`)}</td>
                  <td><Badge tone={statusTone(c.status)}>{t(`support.st_${c.status}`)}</Badge></td>
                  <td>{t(`support.pri_${c.priority}`)}</td>
                  <td>{c.assignee_name ?? '—'}</td>
                  <td className="nowrap">{date(c.updated_at)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ))}
      {data && <Pager total={data.total} limit={data.limit} offset={data.offset} onOffset={setOffset} />}
      <NewCase open={open} onClose={() => setOpen(false)} />
    </Guard>
  )
}

function NewCase({ open, onClose }: { open: boolean; onClose: () => void }) {
  const { t } = useI18n()
  const router = useRouter()
  const { busy, run } = useAction()
  const [subject, setSubject] = useState('')
  const [category, setCategory] = useState('transport')
  const [priority, setPriority] = useState('normal')
  const [account, setAccount] = useState('')
  const [note, setNote] = useState('')
  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    const r = await run(() =>
      api<{ id: string }>('POST', '/v1/admin/support/cases', { subject, category, priority, account_id: account.trim() || undefined, note }),
    )
    if (r) router.push(`/admin/support/${r.id}`)
  }
  return (
    <Modal open={open} title={t('support.new')} onClose={onClose}>
      <form className="form" onSubmit={submit}>
        <TextField label={t('support.subject')} value={subject} onChange={setSubject} required name="subject" />
        <div className="form-row">
          <SelectField label={t('support.category')} value={category} onChange={setCategory} options={categories.map((c) => ({ value: c, label: t(`support.cat_${c}`) }))} />
          <SelectField label={t('support.priority')} value={priority} onChange={setPriority} options={['low', 'normal', 'high'].map((p) => ({ value: p, label: t(`support.pri_${p}`) }))} />
        </div>
        <TextField label={t('support.accountId')} value={account} onChange={setAccount} dir="ltr" name="account_id" />
        <TextField label={t('support.note')} hint={t('support.noteHint')} value={note} onChange={setNote} multiline name="note" maxLength={4000} />
        <div className="row"><span className="spacer" /><button type="button" className="btn" onClick={onClose}>{t('common.cancel')}</button><button className="btn btn-primary" disabled={busy}>{t('common.create')}</button></div>
      </form>
    </Modal>
  )
}
