'use client'

import Link from 'next/link'
import { Fragment, use, useState } from 'react'
import { api } from '@/lib/api'
import { useI18n } from '@/components/providers'
import { useSession } from '@/components/session'
import { Guard } from '@/components/shell'
import { Badge, Empty, ErrorBox, Loading, Ltr, Modal, ReasonField, SelectField, TextField, errorText, useAction, useLoad } from '@/components/ui'
import { caseCategories as categories, caseTone as statusTone, type Case } from '@/components/domain'

interface Detail {
  case: Case
  notes: { id: string; author: string; body: string; created_at: string }[]
  diagnostics: { id: string; data: Record<string, unknown>; reviewed_by: string; created_at: string }[]
  diagnostic_keys: string[]
}

export default function CasePage({ params }: { params: Promise<{ id: string }> }) {
  const { id } = use(params)
  const { t, date, num } = useI18n()
  const { can } = useSession()
  const { data, error, loading, reload } = useLoad<Detail>(`/v1/admin/support/cases/${id}`)
  const { busy, run } = useAction()
  const [note, setNote] = useState('')
  const [edit, setEdit] = useState(false)
  const [diagOpen, setDiagOpen] = useState(false)
  if (loading && !data) return <Loading />
  if (error) return <ErrorBox error={error} onRetry={reload} />
  if (!data) return null
  const c = data.case
  const write = can('support.write')
  return (
    <Guard perm="support.read">
      <div className="page-head">
        <div>
          <h1>#{num(c.number)} — {c.subject}</h1>
          <div className="row small">
            <Badge tone={statusTone(c.status)}>{t(`support.st_${c.status}`)}</Badge>
            <span>{t(`support.cat_${c.category}`)}</span>·<span>{t(`support.pri_${c.priority}`)}</span>·<span>{c.assignee_name ?? '—'}</span>
          </div>
          {c.account_id && (
            <p className="small">{t('support.account')}: {can('accounts.read') ? <Link href={`/admin/accounts/${c.account_id}`}><Ltr>{c.account_email}</Ltr></Link> : <Ltr>{c.account_email}</Ltr>}</p>
          )}
        </div>
        {write && <button className="btn" onClick={() => setEdit(true)}>{t('support.update')}</button>}
      </div>

      <section className="card" aria-labelledby="notes-h">
        <h2 id="notes-h">{t('support.notes')}</h2>
        {data.notes.length === 0 ? <Empty /> : (
          <ol className="stack">
            {data.notes.map((n) => (
              <li key={n.id}>
                <div className="small muted">{n.author} · {date(n.created_at)}</div>
                <div dir="auto">{n.body}</div>
              </li>
            ))}
          </ol>
        )}
        {write && (
          <form
            className="form"
            onSubmit={async (e) => {
              e.preventDefault()
              if (await run(() => api('POST', `/v1/admin/support/cases/${id}/notes`, { body: note }))) { setNote(''); reload() }
            }}
          >
            <TextField label={t('support.addNote')} hint={t('support.noteHint')} value={note} onChange={setNote} multiline name="note" maxLength={4000} />
            <div><button className="btn btn-primary" disabled={busy || !note.trim()}>{t('support.addNote')}</button></div>
          </form>
        )}
      </section>

      <section className="card" aria-labelledby="diag-h">
        <div className="page-head">
          <h2 id="diag-h">{t('support.diagnostics')}</h2>
          {write && <button className="btn btn-sm" onClick={() => setDiagOpen(true)}>{t('support.addDiagnostics')}</button>}
        </div>
        {data.diagnostics.length === 0 ? <Empty /> : data.diagnostics.map((d) => (
          <div key={d.id} className="stack">
            <div className="small muted">{d.reviewed_by} · {date(d.created_at)}</div>
            <dl className="kv" dir="ltr">
              {Object.entries(d.data).map(([k, v]) => (<Fragment key={k}><dt>{k}</dt><dd className="mono">{String(v)}</dd></Fragment>))}
            </dl>
          </div>
        ))}
      </section>

      <EditCase open={edit} c={c} onClose={() => setEdit(false)} onDone={() => { setEdit(false); reload() }} />
      <DiagDialog open={diagOpen} id={id} keys={data.diagnostic_keys} onClose={() => setDiagOpen(false)} onDone={() => { setDiagOpen(false); reload() }} />
    </Guard>
  )
}

function EditCase({ open, c, onClose, onDone }: { open: boolean; c: Case; onClose: () => void; onDone: () => void }) {
  const { t } = useI18n()
  const { busy, run } = useAction()
  const [status, setStatus] = useState(c.status)
  const [priority, setPriority] = useState(c.priority)
  const [category, setCategory] = useState(c.category)
  const [assignee, setAssignee] = useState(c.assigned_to ?? '')
  const [reason, setReason] = useState('')
  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    if (await run(() => api('PATCH', `/v1/admin/support/cases/${c.id}`, { status, priority, category, assigned_to: assignee.trim(), reason }), t('common.done'))) onDone()
  }
  return (
    <Modal open={open} title={t('support.update')} onClose={onClose}>
      <form className="form" onSubmit={submit}>
        <div className="form-row">
          <SelectField label={t('common.status')} value={status} onChange={setStatus} options={['OPEN', 'WAITING', 'RESOLVED', 'CLOSED'].map((s) => ({ value: s, label: t(`support.st_${s}`) }))} />
          <SelectField label={t('support.priority')} value={priority} onChange={setPriority} options={['low', 'normal', 'high'].map((p) => ({ value: p, label: t(`support.pri_${p}`) }))} />
        </div>
        <SelectField label={t('support.category')} value={category} onChange={setCategory} options={categories.map((x) => ({ value: x, label: t(`support.cat_${x}`) }))} />
        <TextField label={t('support.assignee')} value={assignee} onChange={setAssignee} dir="ltr" name="assignee" hint="user id" />
        <ReasonField value={reason} onChange={setReason} />
        <div className="row"><span className="spacer" /><button type="button" className="btn" onClick={onClose}>{t('common.cancel')}</button><button className="btn btn-primary" disabled={busy}>{t('common.save')}</button></div>
      </form>
    </Modal>
  )
}

function DiagDialog({ open, id, keys, onClose, onDone }: { open: boolean; id: string; keys: string[]; onClose: () => void; onDone: () => void }) {
  const { t } = useI18n()
  const { busy, run } = useAction()
  const [json, setJson] = useState('{\n  "gateway_os": "Android 15",\n  "link_state": "READY"\n}')
  const [reason, setReason] = useState('')
  const [err, setErr] = useState('')
  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    let data: unknown
    try {
      data = JSON.parse(json)
    } catch (e2) {
      return setErr(errorText(e2, t))
    }
    setErr('')
    if (await run(() => api('POST', `/v1/admin/support/cases/${id}/diagnostics`, { data, reason }), t('common.done'))) onDone()
  }
  return (
    <Modal open={open} title={t('support.addDiagnostics')} onClose={onClose}>
      <form className="form" onSubmit={submit}>
        <p className="small muted">{t('support.diagnosticsHint', { keys: keys.join(', ') })}</p>
        <TextField label={t('support.diagnosticsJson')} value={json} onChange={setJson} multiline dir="ltr" name="diag" />
        {err && <p className="field-error">{err}</p>}
        <ReasonField value={reason} onChange={setReason} />
        <div className="row"><span className="spacer" /><button type="button" className="btn" onClick={onClose}>{t('common.cancel')}</button><button className="btn btn-primary" disabled={busy}>{t('common.save')}</button></div>
      </form>
    </Modal>
  )
}
