'use client'

import { useI18n } from '@/components/providers'
import { ErrorBox, Loading, Notice, Stat, useLoad } from '@/components/ui'
import { Guard } from '@/components/shell'
import { BarChart, type Point } from '@/components/chart'

interface Dash {
  accounts?: number
  accounts_new_7d?: number
  entitled_accounts?: number
  assigned_pairs?: number
  open_cases?: number
  active_resellers?: number
  open_payouts?: number
  eligible_commissions?: number
  draft_releases?: number
  accounts_daily?: Point[]
  sales_daily?: Point[]
  sales_currency?: string
  sales_30d?: { environment: string; currency: string; count: number; amount_minor: number }[]
  commission_terms_set: boolean
  payment_provider_connected: boolean
}

export default function DashboardPage() {
  const { t, num, money } = useI18n()
  const { data, error, loading, reload } = useLoad<Dash>('/v1/admin/dashboard')
  const stats: [keyof Dash, string][] = [
    ['accounts', 'dashboard.accounts'],
    ['accounts_new_7d', 'dashboard.accountsNew'],
    ['entitled_accounts', 'dashboard.entitled'],
    ['assigned_pairs', 'dashboard.pairs'],
    ['open_cases', 'dashboard.openCases'],
    ['active_resellers', 'dashboard.resellers'],
    ['open_payouts', 'dashboard.openPayouts'],
    ['eligible_commissions', 'dashboard.eligible'],
    ['draft_releases', 'dashboard.drafts'],
  ]
  return (
    <Guard perm="dashboard.view">
      <div className="page-head">
        <h1>{t('dashboard.title')}</h1>
      </div>
      {loading && <Loading />}
      {error ? <ErrorBox error={error} onRetry={reload} /> : null}
      {data && (
        <>
          <div className="grid">
            {stats
              .filter(([k]) => typeof data[k] === 'number')
              .map(([k, label]) => (
                <Stat key={k} label={t(label)} value={num(data[k] as number)} />
              ))}
          </div>
          {(data.accounts_daily || data.sales_daily) && (
            <div className="grid-2 charts">
              {data.accounts_daily && (
                <section className="card"><BarChart title={t('dashboard.chartAccounts')} points={data.accounts_daily} format={(v) => num(v)} /></section>
              )}
              {data.sales_daily && data.sales_currency && (
                <section className="card"><BarChart title={t('dashboard.chartSales')} points={data.sales_daily} format={(v) => money(v, data.sales_currency!)} /></section>
              )}
            </div>
          )}
          {data.sales_30d && (
            <section className="card" aria-labelledby="sales-h">
              <h2 id="sales-h">{t('dashboard.sales30')}</h2>
              {data.sales_30d.length === 0 ? (
                <p className="muted">{t('common.empty')}</p>
              ) : (
                <ul>
                  {data.sales_30d.map((s) => (
                    <li key={s.environment + s.currency}>
                      {t(`accounts.env_${s.environment}`)}: {num(s.count)} — {money(s.amount_minor, s.currency)}
                    </li>
                  ))}
                </ul>
              )}
            </section>
          )}
          <div className="stack">
            {!data.payment_provider_connected && <Notice>{t('dashboard.noPayment')}</Notice>}
            {!data.commission_terms_set && <Notice kind="warn">{t('dashboard.termsMissing')}</Notice>}
            <Notice>{t('dashboard.localLink')}</Notice>
          </div>
        </>
      )}
    </Guard>
  )
}
