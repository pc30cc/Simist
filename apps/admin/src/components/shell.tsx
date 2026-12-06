'use client'

import Link from 'next/link'
import { usePathname, useRouter } from 'next/navigation'
import { useState } from 'react'
import { api, setCsrfToken } from '@/lib/api'
import { useI18n } from './providers'
import { useSession } from './session'

interface Item {
  href: string
  label: string
  perm: string
}

const adminItems: Item[] = [
  { href: '/dashboard', label: 'nav.dashboard', perm: 'dashboard.view' },
  { href: '/accounts', label: 'nav.accounts', perm: 'accounts.read' },
  { href: '/pairs', label: 'nav.pairs', perm: 'pairs.read' },
  { href: '/support', label: 'nav.support', perm: 'support.read' },
  { href: '/catalog', label: 'nav.catalog', perm: 'catalog.read' },
  { href: '/releases', label: 'nav.releases', perm: 'releases.read' },
  { href: '/resellers', label: 'nav.resellers', perm: 'resellers.read' },
  { href: '/commissions', label: 'nav.commissions', perm: 'resellers.read' },
  { href: '/audit', label: 'nav.audit', perm: 'audit.read' },
  { href: '/staff', label: 'nav.staff', perm: 'staff.manage' },
  { href: '/settings', label: 'nav.settings', perm: 'settings.read' },
]

const portalItems: Item[] = [
  { href: '/portal', label: 'nav.portal', perm: 'portal.view' },
  { href: '/portal/customers', label: 'nav.portalCustomers', perm: 'portal.view' },
  { href: '/portal/finance', label: 'nav.portalFinance', perm: 'portal.finance' },
]

export function Shell({ children }: { children: React.ReactNode }) {
  const { t, branding, locale, setLocale, theme, setTheme } = useI18n()
  const { session, can } = useSession()
  const path = usePathname()
  const router = useRouter()
  const [open, setOpen] = useState(false)

  const items = [...adminItems, ...portalItems].filter((i) => can(i.perm))
  const logout = async () => {
    try {
      await api('POST', '/v1/auth/logout')
    } finally {
      setCsrfToken('')
      router.replace('/login')
    }
  }
  const changeLocale = (l: 'fa' | 'en') => {
    api('POST', '/v1/auth/locale', { locale: l }).catch(() => {})
    setLocale(l)
  }
  const active = (href: string) => path === href || (href !== '/portal' && path.startsWith(href + '/'))

  return (
    <div className="shell">
      <a href="#main" className="skip">
        {t('common.skipToContent')}
      </a>
      <aside className="sidebar" data-open={open} aria-label={t('common.menu')}>
        <div className="brand">
          <span className="brand-mark" aria-hidden="true">
            {branding.app_name.slice(0, 1).toUpperCase()}
          </span>
          <span>{branding.app_name}</span>
        </div>
        <nav>
          <ul className="nav">
            {items.map((i) => (
              <li key={i.href}>
                <Link href={i.href} aria-current={active(i.href) ? 'page' : undefined} onClick={() => setOpen(false)}>
                  {t(i.label)}
                </Link>
              </li>
            ))}
            <li className="nav-sep">{session.user.display_name}</li>
            <li>
              <Link href="/me" aria-current={path === '/me' ? 'page' : undefined} onClick={() => setOpen(false)}>
                {t('nav.myAccount')}
              </Link>
            </li>
          </ul>
        </nav>
      </aside>
      <div className="main">
        <header className="topbar">
          <div className="row">
            <button className="btn btn-sm menu-btn" aria-expanded={open} onClick={() => setOpen(!open)}>
              {t('common.menu')}
            </button>
            <span className="badge badge-accent">{t(`roles.${session.user.role}`)}</span>
          </div>
          <div className="topbar-tools">
            <label className="sr-only" htmlFor="lang-select">
              {t('lang.label')}
            </label>
            <select id="lang-select" className="btn-sm" value={locale} onChange={(e) => changeLocale(e.target.value as 'fa' | 'en')}>
              <option value="fa">فارسی</option>
              <option value="en">English</option>
            </select>
            <label className="sr-only" htmlFor="theme-select">
              {t('theme.label')}
            </label>
            <select id="theme-select" className="btn-sm" value={theme} onChange={(e) => setTheme(e.target.value as 'light' | 'dark' | 'system')}>
              <option value="system">{t('theme.system')}</option>
              <option value="light">{t('theme.light')}</option>
              <option value="dark">{t('theme.dark')}</option>
            </select>
            <button className="btn btn-sm" onClick={logout}>
              {t('nav.logout')}
            </button>
          </div>
        </header>
        <main id="main" className="content" tabIndex={-1}>
          {children}
        </main>
      </div>
    </div>
  )
}

/** Shows children only with the permission; otherwise the forbidden note. */
export function Guard({ perm, children }: { perm: string; children: React.ReactNode }) {
  const { can } = useSession()
  const { t } = useI18n()
  if (!can(perm)) return <div className="notice notice-danger">{t('errors.forbidden')}</div>
  return <>{children}</>
}
