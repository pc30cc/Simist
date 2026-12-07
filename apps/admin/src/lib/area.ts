// The site has three separate parts: the public site (/, /pricing, /my for customers), the admin panel (/admin) and
// the reseller panel (/reseller). Staff of both panels share one sign-in API; each panel has its own address.
export type Area = 'admin' | 'reseller'

export function areaOf(path: string | null | undefined): Area {
  return path?.startsWith('/reseller') ? 'reseller' : 'admin'
}

export function loginPath(area: Area): string {
  return `/${area}/login`
}

/** Where a signed-in staff member lands: admins on the dashboard, reseller users on their portal. */
export function homeFor(perms: string[], preferred: Area = 'admin'): string {
  const admin = perms.includes('dashboard.view')
  const reseller = perms.includes('portal.view')
  if (preferred === 'reseller' && reseller) return '/reseller'
  if (admin) return '/admin/dashboard'
  if (reseller) return '/reseller'
  return '/admin/me'
}

/** Only a path inside the given panel: never another origin (open redirect) and never the other panel. */
export function safeNext(n: string | null, area: Area): string | null {
  if (!n || !n.startsWith('/') || n.startsWith('//') || n.startsWith('/\\')) return null
  return n === `/${area}` || n.startsWith(`/${area}/`) ? n : null
}
