'use client'

import Link from 'next/link'
import { useEffect, useState } from 'react'
import { api } from '@/lib/api'
import { useI18n } from '@/components/providers'
import { CustomerShell, takeFragmentToken } from '@/components/customer'
import { Notice } from '@/components/ui'

export default function VerifyPage() {
  const { t } = useI18n()
  const [state, setState] = useState<'working' | 'verified' | 'email_changed' | 'invalid'>('working')
  useEffect(() => {
    const tok = takeFragmentToken()
    const p = tok ? api<{ result: string }>('POST', '/v1/customer/verify', { token: tok }) : Promise.reject(new Error('no token'))
    p.then(
      (r) => setState(r.result === 'email_changed' ? 'email_changed' : 'verified'),
      () => setState('invalid'),
    )
  }, [])
  return (
    <CustomerShell>
      <section className="card auth-card stack">
        <h1>{t('my.title')}</h1>
        {state === 'working' && <p role="status">{t('my.verifying')}</p>}
        {state === 'verified' && <Notice kind="ok">{t('my.verified')}</Notice>}
        {state === 'email_changed' && <Notice kind="ok">{t('my.emailChanged')}</Notice>}
        {state === 'invalid' && <Notice kind="danger">{t('my.tokenInvalid')}</Notice>}
        {state !== 'working' && <Link className="btn btn-primary" href="/my/login">{t('my.login')}</Link>}
      </section>
    </CustomerShell>
  )
}
