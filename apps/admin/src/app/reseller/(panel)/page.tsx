'use client'

import { useState } from 'react'
import Link from 'next/link'
import { api } from '@/lib/api'
import { useI18n } from '@/components/providers'
import { Guard } from '@/components/shell'
import { useSession } from '@/components/session'
import { CopyButton, ErrorBox, Loading, Ltr, Modal, Notice, Stat, useAction, useLoad } from '@/components/ui'
import { WalletList, packagePrices, type CodeCounts, type Package, type Wallet } from '@/components/wallet'

interface Overview {
  reseller: { display_name: string; city: string; status: string }
  wallet: Wallet
  wallets: Wallet[]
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
  const [payWith, setPayWith] = useState('IRT')
  // What each wallet can still spend (balance + credit limit); a currency without a wallet has nothing.
  const available = (cur: string) => {
    const w = data?.wallets.find((x) => x.currency === cur)
    return w ? (w.available_minor ?? w.balance_minor) : 0
  }
  const payable = (p: Package) => packagePrices(p).filter((x) => available(x.currency) >= x.price_minor)
  const openBuy = (p: Package) => {
    setPayWith(payable(p)[0]?.currency ?? 'IRT')
    setBuying(p)
  }
  const [fresh, setFresh] = useState<string[] | null>(null)
  const buy = async () => {
    if (!buying) return
    const r = await run(() => api<{ codes: string[] }>('POST', `/v1/portal/packages/${buying.id}/buy`, { currency: payWith }, { idempotent: true }), t('packages.bought'))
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
          <WalletList wallets={data.wallets} fallback={data.wallet} showCredit />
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
                  const enough = payable(p).length > 0
                  return (
                    <article key={p.id} className="card pkg-card">
                      <h3>{locale === 'fa' ? p.name_fa : p.name_en}</h3>
                      <p className="muted small">{num(p.code_count)} × {locale === 'fa' ? p.product_name_fa : p.product_name_en}</p>
                      {packagePrices(p).map((x) => (
                        <p key={x.currency} className="price-amount">{money(x.price_minor, x.currency)}</p>
                      ))}
                      <p className="small muted">{t('packages.perCode')}: {packagePrices(p).map((x) => money(Math.floor(x.price_minor / p.code_count), x.currency)).join(' / ')}</p>
                      {can('portal.wallet') && (
                        <button className="btn btn-primary" disabled={!enough || busy} onClick={() => openBuy(p)}>{t('packages.buy')}</button>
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
            {buying && payable(buying).length > 1 && (
              <fieldset className="form">
                <legend>{t('currency.payWith')}</legend>
                {payable(buying).map((x) => (
                  <label key={x.currency} className="check">
                    <input type="radio" name="pay_with" value={x.currency} checked={payWith === x.currency} onChange={() => setPayWith(x.currency)} />{' '}
                    {t(`currency.${x.currency}`)}: {money(x.price_minor, x.currency)}
                  </label>
                ))}
              </fieldset>
            )}
            {buying && (() => {
              const x = packagePrices(buying).find((y) => y.currency === payWith)
              const w = data.wallets.find((y) => y.currency === payWith)
              return x ? <p>{t('packages.buyConfirm', { price: money(x.price_minor, x.currency), after: money((w?.balance_minor ?? 0) - x.price_minor, x.currency) })}</p> : null
            })()}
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
