// Browser client for services/api: same origin, session cookie, CSRF header on unsafe methods, one
// Idempotency-Key per logical action (reused on a retry after re-authentication), typed errors.

export class ApiError extends Error {
  status: number
  code: string
  field?: string
  constructor(status: number, code: string, message: string, field?: string) {
    super(message)
    this.status = status
    this.code = code
    this.field = field
  }
}

let csrfToken = ''
export function setCsrfToken(t: string) {
  csrfToken = t
}

type ReauthHandler = () => Promise<boolean>
let reauthHandler: ReauthHandler | null = null
export function setReauthHandler(h: ReauthHandler | null) {
  reauthHandler = h
}

type AuthLostHandler = (code: string) => void
let authLost: AuthLostHandler | null = null
export function setAuthLostHandler(h: AuthLostHandler | null) {
  authLost = h
}

export function newIdempotencyKey(): string {
  const b = new Uint8Array(16)
  crypto.getRandomValues(b)
  return 'web-' + Array.from(b, (x) => x.toString(16).padStart(2, '0')).join('')
}

export interface RequestOptions {
  idempotent?: boolean
  signal?: AbortSignal
}

export async function api<T = unknown>(method: string, path: string, body?: unknown, opts: RequestOptions = {}): Promise<T> {
  const key = opts.idempotent ? newIdempotencyKey() : undefined
  for (let attempt = 0; attempt < 2; attempt++) {
    const headers: Record<string, string> = { Accept: 'application/json' }
    if (body !== undefined) headers['Content-Type'] = 'application/json'
    if (method !== 'GET' && csrfToken) headers['X-CSRF-Token'] = csrfToken
    if (key) headers['Idempotency-Key'] = key
    let res: Response
    try {
      res = await fetch(path, {
        method,
        headers,
        body: body === undefined ? undefined : JSON.stringify(body),
        credentials: 'same-origin',
        cache: 'no-store',
        signal: opts.signal,
      })
    } catch {
      throw new ApiError(0, 'network', 'network error')
    }
    if (res.ok) {
      if (res.status === 204) return undefined as T
      return (await res.json()) as T
    }
    let code = 'internal'
    let message = res.statusText
    let field: string | undefined
    try {
      const j = (await res.json()) as { error?: { code: string; message: string; field?: string } }
      if (j.error) ({ code, message, field } = j.error)
    } catch {
      /* not JSON */
    }
    if (code === 'reauth_required' && attempt === 0 && reauthHandler) {
      if (await reauthHandler()) continue
    }
    if (res.status === 401 && (code === 'unauthenticated' || code === 'mfa_required' || code === 'mfa_enrollment_required')) {
      authLost?.(code)
    }
    throw new ApiError(res.status, code, message, field)
  }
  throw new ApiError(403, 'reauth_required', 'confirmation needed')
}

/** Builds a query string, leaving out empty values. */
export function qs(params: Record<string, string | number | undefined | null>): string {
  const u = new URLSearchParams()
  for (const [k, v] of Object.entries(params)) {
    if (v !== undefined && v !== null && v !== '') u.set(k, String(v))
  }
  const s = u.toString()
  return s ? `?${s}` : ''
}
