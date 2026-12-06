'use client'

import { useState } from 'react'
import { api, qs } from '@/lib/api'
import { useI18n } from '@/components/providers'
import { useSession } from '@/components/session'
import { Guard } from '@/components/shell'
import { Badge, Empty, ErrorBox, Loading, Notice, Pager, TextField, useAction, useLoad } from '@/components/ui'

interface Customer { customer: string; source: string; attributed_at: string; window_ends_at: string; entitled: boolean; purchases: number }

export default function PortalCustomersPage() {
  const { t, date, num } = useI18n()
  const { can } = useSession()
  const [offset, setOffset] = useState(0)
  const { data, error, loading, reload } = useLoad<{ items: Customer[]; total: number; limit: number; offset: number }>(`/v1/portal/customers${qs({ offset })}`)
  const { busy, run } = useAction()
  const [email, setEmail] = useState('')
  const [consent, setConsent] = useState(false)
  return (
    <Guard perm="portal.view">
      <div className="page-head"><h1>{t('nav.portalCustomers')}</h1></div>
      {can('portal.register_customer') && (
        <section className="card" aria-labelledby="reg-h">
          <form
            className="form"
            onSubmit={async (e) => {
              e.preventDefault()
              if (await run(() => api('POST', '/v1/portal/customers', { email, consent_shown: consent }), t('portal.registered'))) {
                setEmail('')
                setConsent(false)
                reload()
              }
            }}
          >
            <h2 id="reg-h">{t('portal.register')}</h2>
            <Notice>{t('portal.registerIntro')}</Notice>
            <TextField label={t('common.email')} type="email" value={email} onChange={setEmail} dir="ltr" required name="customer_email" />
            <label className="check"><input type="checkbox" checked={consent} onChange={(e) => setConsent(e.target.checked)} required /> {t('portal.consent')}</label>
            <div><button className="btn btn-primary" disabled={busy || !consent}>{t('common.create')}</button></div>
          </form>
        </section>
      )}
      {loading && !data && <Loading />}
      {error ? <ErrorBox error={error} onRetry={reload} /> : null}
      {data && (data.items.length === 0 ? <Empty /> : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>{t('commissions.customer')}</th><th>{t('accounts.source')}</th><th>{t('portal.attributedAt')}</th><th>{t('portal.windowEnds')}</th><th>{t('accounts.entitled')}</th><th className="num">{t('portal.purchasesInWindow')}</th></tr></thead>
            <tbody>
              {data.items.map((c, i) => (
                <tr key={i}>
                  <td><bdi dir="ltr">{c.customer}</bdi></td>
                  <td>{t(`portal.source_${c.source}`)}</td>
                  <td className="nowrap">{date(c.attributed_at, false)}</td>
                  <td className="nowrap">{date(c.window_ends_at, false)}</td>
                  <td>{c.entitled ? <Badge tone="ok">{t('common.yes')}</Badge> : <Badge>{t('common.no')}</Badge>}</td>
                  <td className="num">{num(c.purchases)}</td>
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
