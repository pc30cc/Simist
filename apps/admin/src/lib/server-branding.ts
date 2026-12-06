import 'server-only'

export interface Branding {
  app_name: string
  public_domain: string
  support_email: string
}

const fallback: Branding = {
  app_name: process.env.APP_NAME || '2Tell',
  public_domain: process.env.PUBLIC_DOMAIN || '2tell.webyar.app',
  support_email: '',
}

/** Reads the current brand from the API at request time, so a change in Settings needs no rebuild. */
export async function getBranding(): Promise<Branding> {
  const base = process.env.API_INTERNAL_URL || 'http://127.0.0.1:8080'
  try {
    const res = await fetch(`${base}/v1/public/branding`, { cache: 'no-store', signal: AbortSignal.timeout(2000) })
    if (!res.ok) return fallback
    return (await res.json()) as Branding
  } catch {
    return fallback
  }
}
