'use client'

import { useState } from 'react'
import { api, qs } from '@/lib/api'
import { useI18n } from '@/components/providers'
import { Guard } from '@/components/shell'
import { Empty, ErrorBox, Loading, Notice, Pager, useAction, useLoad } from '@/components/ui'

interface Event {
  id: number
  at: string
  actor_name: string | null
  actor_role: string
  action: string
  target_type: string
  target_id: string
  reason: string
  before: unknown
  after: unknown
  ip: string
}

export default function AuditPage() {
  const { t, date, num } = useI18n()
  const [action, setAction] = useState('')
  const [applied, setApplied] = useState('')
  const [offset, setOffset] = useState(0)
  const [verify, setVerify] = useState<{ ok: boolean; checked: number; broken_at?: number } | null>(null)
  const { busy, run } = useAction()
  const { data, error, loading, reload } = useLoad<{ items: Event[]; total: number; limit: number; offset: number }>(`/v1/admin/audit${qs({ action: applied, offset, limit: 50 })}`)
  return (
    <Guard perm="audit.read">
      <div className="page-head">
        <h1>{t('audit.title')}</h1>
        <button className="btn" disabled={busy} onClick={async () => { const r = await run(() => api<{ ok: boolean; checked: number; broken_at?: number }>('GET', '/v1/admin/audit/verify')); if (r) setVerify(r) }}>{t('audit.verify')}</button>
      </div>
      <Notice>{t('audit.intro')}</Notice>
      {verify && (verify.ok ? <Notice kind="ok">{t('audit.verifyOk', { n: num(verify.checked) })}</Notice> : <Notice kind="danger">{t('audit.verifyBroken', { id: String(verify.broken_at) })}</Notice>)}
      <form className="card row" onSubmit={(e) => { e.preventDefault(); setApplied(action.trim()); setOffset(0) }}>
        <label className="sr-only" htmlFor="act">{t('audit.filterAction')}</label>
        <input id="act" dir="ltr" value={action} placeholder={t('audit.filterAction')} onChange={(e) => setAction(e.target.value)} />
        <button className="btn">{t('common.filter')}</button>
      </form>
      {loading && <Loading />}
      {error ? <ErrorBox error={error} onRetry={reload} /> : null}
      {data && (data.items.length === 0 ? <Empty /> : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>{t('audit.at')}</th><th>{t('audit.actor')}</th><th>{t('audit.action')}</th><th>{t('audit.target')}</th><th>{t('common.reason')}</th><th>{t('audit.before')}</th><th>{t('audit.after')}</th></tr></thead>
            <tbody>
              {data.items.map((e) => (
                <tr key={e.id}>
                  <td className="nowrap small">{date(e.at)}</td>
                  <td className="small">{e.actor_name ?? '—'}<div className="muted">{t(`roles.${e.actor_role}`)}</div></td>
                  <td><code className="mono" dir="ltr">{e.action}</code></td>
                  <td className="small"><bdi dir="ltr" className="mono">{e.target_type}:{e.target_id.slice(0, 13)}</bdi></td>
                  <td className="small" dir="auto">{e.reason}</td>
                  <td><pre className="pre" dir="ltr">{e.before ? JSON.stringify(e.before, null, 1) : '—'}</pre></td>
                  <td><pre className="pre" dir="ltr">{e.after ? JSON.stringify(e.after, null, 1) : '—'}</pre></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ))}
      {data && <Pager total={data.total} limit={data.limit} offset={data.offset} onOffset={setOffset} />}
    </Guard>
  )
}
