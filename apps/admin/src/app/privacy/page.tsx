'use client'

import { useI18n } from '@/components/providers'
import { CustomerShell } from '@/components/customer'
import { Notice, useLoad } from '@/components/ui'

// Draft page: the final text needs the owner's decision and a legal review (ADR-0012 §9).
export default function LegalPage() {
  const { t } = useI18n()
  const legal = useLoad<{ terms_version: string; privacy_version: string }>('/v1/public/legal')
  const v = legal.data ? legal.data.privacy_version : '…'
  return (
    <CustomerShell>
      <article className="card stack">
        <h1>{t('legal.privacy')}</h1>
        <p className="muted">{t('legal.draft', { v })}</p>
        <Notice kind="warn">{t('legal.pending')}</Notice>
        <ul>
          <li>{t('legal.principle1')}</li>
          <li>{t('legal.principle2')}</li>
          <li>{t('legal.principle3')}</li>
          <li>{t('legal.principle4')}</li>
        </ul>
      </article>
    </CustomerShell>
  )
}
