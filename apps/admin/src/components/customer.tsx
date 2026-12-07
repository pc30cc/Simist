'use client'

import Link from 'next/link'
import { useI18n } from './providers'

/** Frame of the customer area and the public pages: brand, language switch, a narrow readable column. */
export function CustomerShell({ children, actions, wide }: { children: React.ReactNode; actions?: React.ReactNode; wide?: boolean }) {
  const { t, branding, locale, setLocale } = useI18n()
  return (
    <div className="cust">
      <a href="#main" className="skip">{t('common.skipToContent')}</a>
      <header className="cust-head">
        <Link href="/" className="brand cust-brand">
          <span className="brand-mark" aria-hidden="true">{branding.app_name.slice(0, 1).toUpperCase()}</span>
          <span>{branding.app_name}</span>
        </Link>
        <nav className="row" aria-label={t('common.menu')}>
          <Link href="/pricing" className="btn btn-sm">{t('pricing.title')}</Link>
          <button className="btn btn-sm" onClick={() => setLocale(locale === 'fa' ? 'en' : 'fa')}>
            {locale === 'fa' ? 'English' : 'فارسی'}
          </button>
          {actions}
        </nav>
      </header>
      <main id="main" className={wide ? 'cust-main wide' : 'cust-main'} tabIndex={-1}>
        {children}
      </main>
      <footer className="cust-foot small muted">
        <Link href="/terms">{t('legal.terms')}</Link> · <Link href="/privacy">{t('legal.privacy')}</Link>
        {branding.support_email && (
          <>
            {' '}· <bdi dir="ltr">{branding.support_email}</bdi>
          </>
        )}
        {' '}· <Link href="/reseller/login">{t('home.resellerLink')}</Link>
      </footer>
    </div>
  )
}

/** Reads a single-use token from the URL fragment once and removes it from the address bar. */
export function takeFragmentToken(): string | null {
  const m = /(?:^#|&)t=([A-Za-z0-9_-]{20,})/.exec(location.hash)
  if (location.hash) history.replaceState(null, '', location.pathname + location.search)
  return m?.[1] ?? null
}
