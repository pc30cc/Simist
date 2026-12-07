'use client'

import { useState } from 'react'
import { api, qs } from '@/lib/api'
import { useI18n } from '@/components/providers'
import { useSession } from '@/components/session'
import { Guard } from '@/components/shell'
import { Badge, ConfirmWithReason, Empty, ErrorBox, Loading, Ltr, Modal, Notice, ReasonField, SelectField, TextField, useAction, useLoad } from '@/components/ui'

interface Release { id: string; kind: string; version: string; min_os: string; status: string; notes_fa: string; notes_en: string; created_by: string; created_at: string }
interface Data { items: Release[]; adoption: { kind: string; version: string; pairs: number }[] }

const flow: Record<string, string[]> = { DRAFT: ['APPROVED', 'WITHDRAWN'], APPROVED: ['PUBLISHED', 'DRAFT', 'WITHDRAWN'], PUBLISHED: ['WITHDRAWN'], WITHDRAWN: [] }

export default function ReleasesPage() {
  const { t, date, num, locale } = useI18n()
  const { can } = useSession()
  const [kind, setKind] = useState('')
  const { data, error, loading, reload } = useLoad<Data>(`/v1/admin/releases${qs({ kind })}`)
  const [newOpen, setNewOpen] = useState(false)
  const [move, setMove] = useState<{ r: Release; to: string } | null>(null)
  const { run } = useAction()
  const write = can('releases.write')
  return (
    <Guard perm="releases.read">
      <div className="page-head">
        <h1>{t('releases.title')}</h1>
        <div className="row">
          <select aria-label={t('releases.kind')} value={kind} onChange={(e) => setKind(e.target.value)}>
            <option value="">{t('common.all')}</option>
            {['app_android', 'app_ios', 'compatibility'].map((k) => <option key={k} value={k}>{t(`releases.kind_${k}`)}</option>)}
          </select>
          {write && <button className="btn btn-primary" onClick={() => setNewOpen(true)}>{t('releases.new')}</button>}
        </div>
      </div>
      <Notice>{t('releases.noSigning')}</Notice>
      {loading && <Loading />}
      {error ? <ErrorBox error={error} onRetry={reload} /> : null}
      {data && (
        <>
          {data.items.length === 0 ? <Empty /> : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>{t('releases.kind')}</th><th>{t('releases.version')}</th><th>{t('releases.minOs')}</th><th>{t('common.status')}</th><th>{t('releases.notesFa')}</th><th>{t('common.createdAt')}</th><th>{t('common.actions')}</th></tr></thead>
                <tbody>
                  {data.items.map((r) => (
                    <tr key={r.id}>
                      <td>{t(`releases.kind_${r.kind}`)}</td>
                      <td><Ltr mono>{r.version}</Ltr></td>
                      <td><Ltr>{r.min_os || '—'}</Ltr></td>
                      <td><Badge tone={r.status === 'PUBLISHED' ? 'ok' : r.status === 'WITHDRAWN' ? 'danger' : 'warn'}>{t(`releases.st_${r.status}`)}</Badge></td>
                      <td className="small">{locale === 'fa' ? r.notes_fa : r.notes_en}</td>
                      <td className="nowrap">{date(r.created_at, false)} <span className="muted small">({r.created_by})</span></td>
                      <td className="row">
                        {write && (flow[r.status] ?? []).map((to) => (
                          <button key={to} className="btn btn-sm" onClick={() => setMove({ r, to })}>{t('releases.moveTo')} {t(`releases.st_${to}`)}</button>
                        ))}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          <section className="card" aria-labelledby="adopt-h">
            <h2 id="adopt-h">{t('releases.adoption')}</h2>
            {data.adoption.length === 0 ? <Empty /> : (
              <ul>{data.adoption.map((a) => <li key={a.kind + a.version}>{t(`releases.kind_${a.kind}`)} <Ltr mono>{a.version}</Ltr>: {num(a.pairs)} {t('releases.pairsCount')}</li>)}</ul>
            )}
          </section>
        </>
      )}
      <NewRelease open={newOpen} onClose={() => setNewOpen(false)} onDone={() => { setNewOpen(false); reload() }} />
      <ConfirmWithReason
        open={move !== null}
        title={move ? `${move.r.version} → ${t(`releases.st_${move.to}`)}` : ''}
        onClose={() => setMove(null)}
        onConfirm={async (reason) => {
          if (await run(() => api('POST', `/v1/admin/releases/${move!.r.id}/status`, { status: move!.to, reason }), t('common.done'))) { setMove(null); reload() }
        }}
      />
    </Guard>
  )
}

function NewRelease({ open, onClose, onDone }: { open: boolean; onClose: () => void; onDone: () => void }) {
  const { t } = useI18n()
  const { busy, run } = useAction()
  const [kind, setKind] = useState('app_android')
  const [version, setVersion] = useState('')
  const [minOs, setMinOs] = useState('')
  const [fa, setFa] = useState('')
  const [en, setEn] = useState('')
  const [reason, setReason] = useState('')
  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    if (await run(() => api('POST', '/v1/admin/releases', { kind, version, min_os: minOs, notes_fa: fa, notes_en: en, reason }), t('common.done'))) onDone()
  }
  return (
    <Modal open={open} title={t('releases.new')} onClose={onClose}>
      <form className="form" onSubmit={submit}>
        <SelectField label={t('releases.kind')} value={kind} onChange={setKind} options={['app_android', 'app_ios', 'compatibility'].map((k) => ({ value: k, label: t(`releases.kind_${k}`) }))} />
        <div className="form-row">
          <TextField label={t('releases.version')} value={version} onChange={setVersion} dir="ltr" required name="version" placeholder="1.0.0" />
          <TextField label={t('releases.minOs')} value={minOs} onChange={setMinOs} dir="ltr" name="min_os" />
        </div>
        <TextField label={t('releases.notesFa')} value={fa} onChange={setFa} multiline name="notes_fa" />
        <TextField label={t('releases.notesEn')} value={en} onChange={setEn} multiline dir="ltr" name="notes_en" />
        <ReasonField value={reason} onChange={setReason} />
        <div className="row"><span className="spacer" /><button type="button" className="btn" onClick={onClose}>{t('common.cancel')}</button><button className="btn btn-primary" disabled={busy}>{t('common.create')}</button></div>
      </form>
    </Modal>
  )
}
