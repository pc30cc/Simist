import type { Metadata, Viewport } from 'next'
import { cookies, headers } from 'next/headers'
import './globals.css'
import { Providers } from '@/components/providers'
import { getBranding } from '@/lib/server-branding'
import { dictionaries, dirOf, isLocale, translate, type Locale } from '@/lib/i18n'

async function locale(): Promise<Locale> {
  const c = (await cookies()).get('locale')?.value
  return isLocale(c) ? c : 'fa'
}

export async function generateMetadata(): Promise<Metadata> {
  const [b, l] = await Promise.all([getBranding(), locale()])
  return {
    title: { default: translate(dictionaries[l], 'common.appPanel', { app: b.app_name }), template: `%s · ${b.app_name}` },
    robots: { index: false, follow: false },
    icons: { icon: [{ url: '/favicon.ico', sizes: 'any' }, { url: '/favicon.svg', type: 'image/svg+xml' }], apple: '/apple-touch-icon.png' },
    manifest: '/site.webmanifest',
    referrer: 'no-referrer',
  }
}

export const viewport: Viewport = {
  width: 'device-width',
  initialScale: 1,
  themeColor: [
    { media: '(prefers-color-scheme: light)', color: '#f5f7f8' },
    { media: '(prefers-color-scheme: dark)', color: '#0a1126' },
  ],
}

export default async function RootLayout({ children }: { children: React.ReactNode }) {
  const [b, l, jar] = await Promise.all([getBranding(), locale(), cookies()])
  await headers() // dynamic rendering: each response gets its own CSP nonce (proxy.ts)
  const theme = jar.get('theme')?.value
  const dataTheme = theme === 'light' || theme === 'dark' ? theme : undefined
  return (
    <html lang={l} dir={dirOf(l)} data-theme={dataTheme}>
      <body>
        <Providers locale={l} branding={b} theme={dataTheme ?? 'system'}>
          {children}
        </Providers>
      </body>
    </html>
  )
}
