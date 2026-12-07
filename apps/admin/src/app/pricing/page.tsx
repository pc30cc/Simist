'use client'

import Link from 'next/link'
import { useI18n } from '@/components/providers'
import { CustomerShell } from '@/components/customer'
import { Badge, Empty, ErrorBox, Loading, Notice, useLoad } from '@/components/ui'

interface Plan {
  sku: string
  name_fa: string
  name_en: string
  kind: string
  duration_days: number | null
  trial_days: number | null
  prices: { region: string; currency: string; amount_minor: number; status: string }[]
}

// Public pricing, from the same data as the pricing panel. Nothing here takes a payment.
export default function PricingPage() {
  const { t, locale, money, num } = useI18n()
  const { data, error, loading, reload } = useLoad<{ plans: Plan[] }>('/v1/public/pricing')
  return (
    <CustomerShell wide>
      <div>
        <h1>{t('pricing.title')}</h1>
        <Notice>{t('pricing.publicIntro')}</Notice>
        {loading && <Loading />}
        {error ? <ErrorBox error={error} onRetry={reload} /> : null}
        {data && (data.plans.length === 0 ? <Empty /> : (
          <div className="price-grid">
            {data.plans.map((p) => (
              <section key={p.sku} className="card price-card" aria-label={locale === 'fa' ? p.name_fa : p.name_en}>
                <h2>{locale === 'fa' ? p.name_fa : p.name_en}</h2>
                <p className="muted">{p.duration_days ? t('pricing.perDuration', { days: num(p.duration_days) }) : t('pricing.lifetime')}</p>
                {p.prices.length === 0 ? <p className="muted">{t('pricing.noPrices')}</p> : p.prices.map((pr) => (
                  <div key={pr.region + pr.currency} className="row">
                    <span className="price-amount">{money(pr.amount_minor, pr.currency)}</span>
                    {pr.status === 'APPROVED' ? <Badge tone="ok">{t('pricing.approved')}</Badge> : <Badge tone="warn">{t('pricing.draft')}</Badge>}
                  </div>
                ))}
                {p.trial_days ? <p><Badge tone="accent">{t('pricing.trial', { days: num(p.trial_days) })}</Badge></p> : null}
              </section>
            ))}
          </div>
        ))}
        <p className="muted small">{t('pricing.storeRules')}</p>
        <p><Link className="btn btn-primary" href="/my/signup">{t('my.signup')}</Link></p>
      </div>
    </CustomerShell>
  )
}
