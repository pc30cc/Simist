'use client'

import { useI18n } from '@/components/providers'
import { useSession } from '@/components/session'
import { Guard } from '@/components/shell'
import { BalanceTable, type Balance } from '@/components/domain'
import { CopyButton, ErrorBox, Loading, Ltr, Notice, Stat, useLoad } from '@/components/ui'
import { formatBps } from '@/lib/format'

interface Overview {
  reseller: { display_name: string; city: string; status: string; referral_code: string }
  referral_url: string
  attribution_window_days: number
  commission_hold_days: number
  commission_rate_bps: number | null
  commission_base: string
  customers: number
  customers_in_window: number
  balances?: Balance[]
}

export default function PortalPage() {
  const { t, num, locale } = useI18n()
  const { can } = useSession()
  const { data, error, loading, reload } = useLoad<Overview>('/v1/portal/overview')
  return (
    <Guard perm="portal.view">
      {loading && !data && <Loading />}
      {error ? <ErrorBox error={error} onRetry={reload} /> : null}
      {data && (
        <>
          <div className="page-head">
            <div>
              <h1>{data.reseller.display_name}</h1>
              <p className="muted small">{t('portal.title')}</p>
            </div>
          </div>
          <section className="card" aria-labelledby="link-h">
            <h2 id="link-h">{t('portal.yourLink')}</h2>
            <div className="row"><Ltr mono>{data.referral_url}</Ltr><CopyButton text={data.referral_url} /></div>
            <p>{t('portal.yourCode')}: <Ltr mono>{data.reseller.referral_code}</Ltr></p>
            <Notice>{t('portal.transparency', { days: num(data.attribution_window_days) })}</Notice>
            <Notice>{t('portal.pairNote')}</Notice>
          </section>
          <div className="grid">
            <Stat label={t('portal.customers')} value={num(data.customers)} />
            <Stat label={t('portal.inWindow')} value={num(data.customers_in_window)} />
          </div>
          <section className="card" aria-labelledby="terms-h">
            <h2 id="terms-h">{t('portal.terms')}</h2>
            <dl className="kv">
              <dt>{t('portal.rate')}</dt><dd>{formatBps(data.commission_rate_bps, locale) ?? t('portal.notDecided')}</dd>
              <dt>{t('portal.base')}</dt><dd>{data.commission_base || t('portal.notDecided')}</dd>
              <dt>{t('portal.hold')}</dt><dd>{t('common.days', { n: num(data.commission_hold_days) })}</dd>
            </dl>
          </section>
          {can('portal.finance') && data.balances && (
            <section className="card" aria-labelledby="bal-h">
              <h2 id="bal-h">{t('resellers.balances')}</h2>
              <BalanceTable balances={data.balances} />
            </section>
          )}
        </>
      )}
    </Guard>
  )
}
