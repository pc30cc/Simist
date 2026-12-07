'use client'

import Link from 'next/link'
import { useI18n } from '@/components/providers'
import { CustomerShell } from '@/components/customer'
import { Notice } from '@/components/ui'

// The public home page. The admin panel lives at /admin and the reseller panel at /reseller; neither is linked
// from here except the reseller sign-in in the footer. No claim goes beyond what has been verified on phones.
export default function Home() {
  const { t } = useI18n()
  const features = [1, 2, 3].map((n) => ({ title: t(`home.f${n}Title`), body: t(`home.f${n}Body`) }))
  return (
    <CustomerShell wide actions={<Link href="/my/login" className="btn btn-sm">{t('home.signIn')}</Link>}>
      <section className="hero">
        <span className="brand-logo" aria-hidden="true">
          {/* eslint-disable-next-line @next/next/no-img-element */}
          <img className="on-light hero-mark" src="/brand/D2-mark-on-light.svg" alt="" width={320} height={160} />
          {/* eslint-disable-next-line @next/next/no-img-element */}
          <img className="on-dark hero-mark" src="/brand/D2-mark-on-dark.svg" alt="" width={320} height={160} />
        </span>
        <h1>{t('home.title')}</h1>
        <p className="hero-lead">{t('home.lead')}</p>
        <div className="row">
          <Link className="btn btn-primary" href="/my/signup">{t('home.start')}</Link>
          <Link className="btn" href="/pricing">{t('home.seePricing')}</Link>
        </div>
      </section>
      <Notice>{t('home.status')}</Notice>
      <section aria-labelledby="features-title">
        <h2 id="features-title">{t('home.featuresTitle')}</h2>
        <div className="price-grid">
          {features.map((f) => (
            <article key={f.title} className="card">
              <h3>{f.title}</h3>
              <p className="muted">{f.body}</p>
            </article>
          ))}
        </div>
      </section>
    </CustomerShell>
  )
}
