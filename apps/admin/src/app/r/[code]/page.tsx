import { cookies } from 'next/headers'
import { dictionaries, isLocale, translate } from '@/lib/i18n'
import { formatNumber } from '@/lib/format'

interface Referral {
  code: string
  reseller_name: string
  city: string
  attribution_window_days: number
  branding: { app_name: string }
}

// Public, transparent referral notice: who referred the visitor and for how long. Nothing is stored or tracked here.
export default async function ReferralPage({ params }: { params: Promise<{ code: string }> }) {
  const { code } = await params
  const c = (await cookies()).get('locale')?.value
  const l = isLocale(c) ? c : 'fa'
  const d = dictionaries[l]
  const base = process.env.API_INTERNAL_URL || 'http://127.0.0.1:8080'
  let r: Referral | null = null
  if (/^[A-Za-z0-9]{4,16}$/.test(code)) {
    try {
      const res = await fetch(`${base}/v1/public/referrals/${encodeURIComponent(code)}`, { cache: 'no-store', signal: AbortSignal.timeout(2000) })
      if (res.ok) r = (await res.json()) as Referral
    } catch {
      r = null
    }
  }
  return (
    <div className="auth-wrap">
      <main className="card auth-card" id="main">
        {r ? (
          <>
            <h1>{translate(d, 'referral.title', { shop: r.reseller_name })}</h1>
            <p>
              {translate(d, 'referral.body', {
                shop: r.reseller_name,
                city: r.city ? ` (${r.city})` : '',
                app: r.branding.app_name,
                days: formatNumber(r.attribution_window_days, l),
              })}
            </p>
            <p className="muted small">{translate(d, 'referral.privacy')}</p>
            <p>
              <a className="btn btn-primary" href={`/my/signup?ref=${encodeURIComponent(r.code)}`}>
                {translate(d, 'my.signup')}
              </a>
            </p>
          </>
        ) : (
          <p>{translate(d, 'referral.notFound')}</p>
        )}
      </main>
    </div>
  )
}
