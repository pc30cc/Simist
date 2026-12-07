'use client'

import { useState } from 'react'
import Link from 'next/link'
import { api } from '@/lib/api'
import { useI18n } from '@/components/providers'
import { Guard } from '@/components/shell'
import { useSession } from '@/components/session'
import { CopyButton, ErrorBox, Loading, Ltr, Modal, Notice, Stat, useAction, useLoad } from '@/components/ui'
import { WalletStats, type CodeCounts, type Package, type Wallet } from '@/components/wallet'

interface Overview {
  reseller: { display_name: string; city: string; status: string }
  wallet: Wallet
  codes: CodeCounts
  low_codes: boolean
  packages: Package[]
  open_topups: number
  code_validity_days: number
  redeem_url: string
}

// The reseller's whole job in one place: balance, unused codes, and packages to buy.
export default function ResellerHome() {
  const { t, num, money, locale } = useI18n()
  const { can } = useSession()
  const { data, error, loading, reload } = useLoad<Overview>('/v1/portal/overview')
  const { busy, run } = useAction()
  const [buying, setBuying] = useState<Package | null>(null)
  const [fresh, setFresh] = useState<string[] | null>(null)
  const buy = async () => {
    if (!buying) return
    const r = await run(() => api<{ codes: string[] }>('POST', `/v1/portal/packages/${buying.id}/buy`, {}, { idempotent: true }), t('packages.bought'))
    setBuying(null)
    if (r) {
      setFresh(r.codes)
      reload()
    }
  }
  return (
    <Guard perm="portal.view">
      {loading && !data && <Loading />}
      {error ? <ErrorBox error={error} onRetry={reload} /> : null}
      {data && (
        <>
          <div className="page-head">
            <div>
              <h1>{data.reseller.display_name}</h1>
              <p className="muted small">{t('portal.title')}</p>
            </div>
            <Link className="btn" href="/reseller/wallet">{t('wallet.topupRequest')}</Link>
          </div>
          {data.low_codes && <Notice kind="warn">{t('codes.lowWarning')}</Notice>}
          <WalletStats wallet={data.wallet} showCredit />
          <div className="grid">
            <Stat label={t('codes.st_AVAILABLE')} value={<Link href="/reseller/codes">{num(data.codes.available)}</Link>} />
            <Stat label={t('codes.st_REDEEMED')} value={num(data.codes.redeemed)} />
            <Stat label={t('codes.st_EXPIRED')} value={num(data.codes.expired)} />
          </div>
          <section className="card" aria-labelledby="how-h">
            <h2 id="how-h">{t('codes.title')}</h2>
            <p>{t('codes.howTo')}</p>
            <p className="row"><Ltr mono>{data.redeem_url}</Ltr><CopyButton text={data.redeem_url} /></p>
          </section>
          <section aria-labelledby="pk-h">
            <h2 id="pk-h">{t('packages.title')}</h2>
            <p className="muted small">{t('packages.validity', { days: num(data.code_validity_days) })}</p>
            {data.packages.length === 0 ? <p className="muted">{t('packages.none')}</p> : (
              <div className="price-grid">
                {data.packages.map((p) => {
                  const enough = (data.wallet.available_minor ?? data.wallet.balance_minor) >= p.price_minor || data.wallet.currency !== p.currency
                  return (
                    <article key={p.id} className="card pkg-card">
                      <h3>{locale === 'fa' ? p.name_fa : p.name_en}</h3>
                      <p className="muted small">{num(p.code_count)} × {locale === 'fa' ? p.product_name_fa : p.product_name_en}</p>
                      <p className="price-amount">{money(p.price_minor, p.currency)}</p>
                      <p className="small muted">{t('packages.perCode')}: {money(Math.floor(p.price_minor / p.code_count), p.currency)}</p>
                      {can('portal.wallet') && (
                        <button className="btn btn-primary" disabled={!enough || busy} onClick={() => setBuying(p)}>{t('packages.buy')}</button>
                      )}
                      {!enough && <p className="small text-danger">{t('packages.notEnough')}</p>}
                    </article>
                  )
                })}
              </div>
            )}
          </section>
          <Modal
            open={buying !== null}
            title={buying ? t('packages.buyTitle', { name: locale === 'fa' ? buying.name_fa : buying.name_en }) : ''}
            onClose={() => setBuying(null)}
            actions={
              <>
                <button className="btn btn-primary" disabled={busy} onClick={buy}>{t('packages.buy')}</button>
                <button className="btn" onClick={() => setBuying(null)}>{t('common.cancel')}</button>
              </>
            }
          >
            {buying && <p>{t('packages.buyConfirm', { price: money(buying.price_minor, buying.currency), after: money(data.wallet.balance_minor - buying.price_minor, buying.currency) })}</p>}
          </Modal>
          <Modal open={fresh !== null} title={t('codes.newCodes')} onClose={() => setFresh(null)} actions={<><CopyButton text={(fresh ?? []).join('\n')} /><Link className="btn" href="/reseller/codes">{t('nav.portalCodes')}</Link></>}>
            <div className="code-list">{(fresh ?? []).map((c) => <code key={c}>{c}</code>)}</div>
            <p className="muted small">{t('codes.newCodesNote')}</p>
          </Modal>
        </>
      )}
    </Guard>
  )
}
