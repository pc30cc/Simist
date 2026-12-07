'use client'

import { useState } from 'react'
import { qs } from '@/lib/api'
import { useI18n } from '@/components/providers'
import { Guard } from '@/components/shell'
import { Badge, CopyButton, Empty, ErrorBox, Loading, Pager, useLoad } from '@/components/ui'
import { codeTone, codesText, type Code } from '@/components/wallet'

const statuses = ['AVAILABLE', 'REDEEMED', 'EXPIRED', 'REFUNDED'] as const

export default function ResellerCodes() {
  const { t, date, locale } = useI18n()
  const [status, setStatus] = useState<string>('AVAILABLE')
  const [offset, setOffset] = useState(0)
  const { data, error, loading, reload } = useLoad<{ items: Code[]; total: number; limit: number; offset: number }>(
    `/v1/portal/codes${qs({ status, offset, limit: 100 })}`,
  )
  return (
    <Guard perm="portal.view">
      <div className="page-head">
        <h1>{t('codes.title')}</h1>
        {status === 'AVAILABLE' && data && data.items.length > 0 && (
          <div className="row no-print">
            <CopyButton text={codesText(data.items)} />
            <button className="btn" onClick={() => window.print()}>{t('codes.print')}</button>
          </div>
        )}
      </div>
      <div className="row no-print" role="group" aria-label={t('codes.status')}>
        {statuses.map((s) => (
          <button key={s} className={`btn btn-sm ${status === s ? 'btn-primary' : ''}`} aria-pressed={status === s} onClick={() => { setStatus(s); setOffset(0) }}>
            {t(`codes.st_${s}`)}
          </button>
        ))}
      </div>
      {loading && !data && <Loading />}
      {error ? <ErrorBox error={error} onRetry={reload} /> : null}
      {data && (data.items.length === 0 ? <Empty /> : (
        <div className="table-wrap">
          <table>
            <thead>
              <tr>
                <th>{t('codes.code')}</th>
                <th>{t('codes.product')}</th>
                <th>{t('codes.status')}</th>
                <th>{status === 'REDEEMED' ? t('codes.redeemedAt') : t('codes.expires')}</th>
                {status === 'REDEEMED' && <th>{t('codes.customer')}</th>}
                <th>{t('codes.source')}</th>
              </tr>
            </thead>
            <tbody>
              {data.items.map((c) => (
                <tr key={c.id}>
                  <td className="nowrap">
                    {c.code ? <span className="row"><bdi dir="ltr" className="mono">{c.code}</bdi><span className="no-print"><CopyButton text={c.code} /></span></span> : <bdi dir="ltr" className="mono muted">••••-••••-{c.last4}</bdi>}
                  </td>
                  <td>{locale === 'fa' ? c.product_name_fa : c.product_name_en}</td>
                  <td><Badge tone={codeTone(c.status)}>{t(`codes.st_${c.status}`)}</Badge></td>
                  <td className="nowrap">{date(status === 'REDEEMED' ? c.redeemed_at : c.expires_at, false)}</td>
                  {status === 'REDEEMED' && <td><bdi dir="ltr">{c.customer ?? '—'}</bdi></td>}
                  <td>{t(`codes.source_${c.order_source}`)}</td>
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
