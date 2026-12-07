'use client'

import { useState } from 'react'
import Link from 'next/link'
import { api, qs } from '@/lib/api'
import { useI18n } from '@/components/providers'
import { useSession } from '@/components/session'
import { Guard } from '@/components/shell'
import { Badge, ConfirmWithReason, Empty, ErrorBox, Loading, Ltr, Notice, useAction, useLoad } from '@/components/ui'

interface Pair {
  id: string
  account_id: string
  gateway_os: string
  gateway_app_version: string
  companion_os: string
  companion_app_version: string
  compatibility: string
  assigned_at: string
  released_at: string | null
}

const tone = (c: string) => (c === 'COMPATIBLE' ? 'ok' : c === 'LIMITED' ? 'warn' : c === 'UNSUPPORTED' ? 'danger' : undefined)

export default function PairsPage() {
  const { t, date } = useI18n()
  const { can } = useSession()
  const [compat, setCompat] = useState('')
  const [release, setRelease] = useState<string | null>(null)
  const { run } = useAction()
  const { data, error, loading, reload } = useLoad<{ items: Pair[] }>(`/v1/admin/device-pairs${qs({ compatibility: compat })}`)
  return (
    <Guard perm="pairs.read">
      <div className="page-head">
        <h1>{t('pairs.title')}</h1>
        <select aria-label={t('pairs.compatibility')} value={compat} onChange={(e) => setCompat(e.target.value)}>
          <option value="">{t('common.all')}</option>
          {['COMPATIBLE', 'LIMITED', 'UNSUPPORTED', 'UNKNOWN'].map((c) => (
            <option key={c} value={c}>{t(`pairs.${c}`)}</option>
          ))}
        </select>
      </div>
      <Notice>{t('pairs.intro')}</Notice>
      {loading && <Loading />}
      {error ? <ErrorBox error={error} onRetry={reload} /> : null}
      {data && (data.items.length === 0 ? <Empty /> : (
        <div className="table-wrap">
          <table>
            <thead>
              <tr>
                <th>{t('pairs.gateway')}</th>
                <th>{t('pairs.companion')}</th>
                <th>{t('pairs.compatibility')}</th>
                <th>{t('pairs.assigned')}</th>
                <th>{t('common.status')}</th>
                <th>{t('common.actions')}</th>
              </tr>
            </thead>
            <tbody>
              {data.items.map((p) => (
                <tr key={p.id}>
                  <td><Ltr>{p.gateway_os} · {p.gateway_app_version}</Ltr></td>
                  <td><Ltr>{p.companion_os} · {p.companion_app_version}</Ltr></td>
                  <td><Badge tone={tone(p.compatibility)}>{t(`pairs.${p.compatibility}`)}</Badge></td>
                  <td className="nowrap">{date(p.assigned_at, false)}</td>
                  <td>{p.released_at ? <Badge>{t('pairs.released')}</Badge> : <Badge tone="ok">{t('accounts.active')}</Badge>}</td>
                  <td className="row">
                    {can('accounts.read') && <Link className="btn btn-sm" href={`/admin/accounts/${p.account_id}`}>{t('common.details')}</Link>}
                    {can('pairs.release') && !p.released_at && (
                      <button className="btn btn-sm" onClick={() => setRelease(p.id)}>{t('pairs.release')}</button>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ))}
      <ConfirmWithReason
        open={release !== null}
        title={t('pairs.release')}
        note={t('pairs.releaseNote')}
        onClose={() => setRelease(null)}
        onConfirm={async (reason) => {
          const r = await run(() => api('POST', `/v1/admin/device-pairs/${release}/release`, { reason }), t('common.done'))
          if (r) { setRelease(null); reload() }
        }}
      />
    </Guard>
  )
}
