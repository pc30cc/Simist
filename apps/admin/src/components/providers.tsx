'use client'

import { createContext, useCallback, useContext, useMemo, useState } from 'react'
import { useRouter } from 'next/navigation'
import { dictionaries, translate, type Locale } from '@/lib/i18n'
import { formatDate, formatMoney, formatNumber } from '@/lib/format'

export interface Branding {
  app_name: string
  public_domain: string
  support_email: string
}

type T = (key: string, vars?: Record<string, string | number>) => string

interface I18n {
  locale: Locale
  t: T
  branding: Branding
  setBranding: (b: Branding) => void
  setLocale: (l: Locale) => void
  theme: string
  setTheme: (t: 'light' | 'dark' | 'system') => void
  money: (minor: number, currency: string) => string
  date: (iso: string | null | undefined, withTime?: boolean) => string
  num: (n: number) => string
}

const I18nCtx = createContext<I18n | null>(null)

interface Toast {
  id: number
  text: string
  error?: boolean
}
const ToastCtx = createContext<(text: string, error?: boolean) => void>(() => {})

function setCookie(name: string, value: string) {
  const secure = location.protocol === 'https:' ? '; Secure' : ''
  document.cookie = `${name}=${value}; Path=/; Max-Age=31536000; SameSite=Strict${secure}`
}

export function Providers({ locale, branding: initialBranding, theme: initialTheme, children }: {
  locale: Locale
  branding: Branding
  theme: string
  children: React.ReactNode
}) {
  const router = useRouter()
  const [branding, setBranding] = useState(initialBranding)
  const [theme, setThemeState] = useState(initialTheme)
  const [toasts, setToasts] = useState<Toast[]>([])
  const dict = dictionaries[locale]

  const t = useCallback<T>((key, vars) => translate(dict, key, { app: branding.app_name, ...vars }), [dict, branding.app_name])

  const setLocale = useCallback(
    (l: Locale) => {
      setCookie('locale', l)
      router.refresh()
    },
    [router],
  )
  const setTheme = useCallback((v: 'light' | 'dark' | 'system') => {
    setCookie('theme', v)
    setThemeState(v)
    if (v === 'system') document.documentElement.removeAttribute('data-theme')
    else document.documentElement.setAttribute('data-theme', v)
  }, [])

  const value = useMemo<I18n>(
    () => ({
      locale,
      t,
      branding,
      setBranding,
      setLocale,
      theme,
      setTheme,
      money: (m, c) => formatMoney(m, c, locale),
      date: (iso, withTime = true) => formatDate(iso, locale, withTime),
      num: (n) => formatNumber(n, locale),
    }),
    [locale, t, branding, setLocale, theme, setTheme],
  )

  const toast = useCallback((text: string, error = false) => {
    const id = Date.now() + Math.random()
    setToasts((x) => [...x, { id, text, error }])
    setTimeout(() => setToasts((x) => x.filter((y) => y.id !== id)), 5000)
  }, [])

  return (
    <I18nCtx.Provider value={value}>
      <ToastCtx.Provider value={toast}>
        {children}
        <div className="toasts" role="status" aria-live="polite">
          {toasts.map((x) => (
            <div key={x.id} className={x.error ? 'toast toast-error' : 'toast'}>
              {x.text}
            </div>
          ))}
        </div>
      </ToastCtx.Provider>
    </I18nCtx.Provider>
  )
}

export function useI18n(): I18n {
  const v = useContext(I18nCtx)
  if (!v) throw new Error('useI18n outside Providers')
  return v
}

export function useToast() {
  return useContext(ToastCtx)
}
