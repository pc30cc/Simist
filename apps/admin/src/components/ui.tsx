'use client'

import { useCallback, useEffect, useId, useRef, useState } from 'react'
import { ApiError, api } from '@/lib/api'
import { useI18n, useToast } from './providers'

export function errorText(e: unknown, t: (k: string) => string): string {
  if (e instanceof ApiError) {
    switch (e.code) {
      case 'forbidden':
        return t('errors.forbidden')
      case 'not_found':
        return t('errors.notFound')
      case 'network':
        return t('errors.network')
      case 'reseller_inactive':
      case 'insufficient_balance':
      case 'code_invalid':
      case 'code_used':
      case 'code_expired':
        return t(`errors.${e.code}`)
      case 'rate_limited':
        return t('auth.rateLimited')
      case 'invalid_credentials':
        return t('auth.invalid')
      case 'invalid_code':
        return t('auth.invalidCode')
      case 'validation_failed':
      case 'conflict':
      case 'idempotency_key_reused':
        // The API's message is a short English explanation of the rule; shown after the localized summary.
        return `${t(e.code === 'conflict' ? 'errors.conflict' : 'errors.validation')} (${e.message})`
    }
    return `${t('errors.generic')} (${e.code})`
  }
  return t('errors.generic')
}

/** Loads JSON from a GET endpoint; reload() refetches. */
export function useLoad<T>(path: string | null) {
  const [data, setData] = useState<T | null>(null)
  const [error, setError] = useState<unknown>(null)
  const [done, setDone] = useState('')
  const [n, setN] = useState(0)
  const key = path ? `${path}#${n}` : ''
  useEffect(() => {
    if (!path) return
    const ctl = new AbortController()
    api<T>('GET', path, undefined, { signal: ctl.signal })
      .then((d) => {
        setData(d)
        setError(null)
        setDone(`${path}#${n}`)
      })
      .catch((e) => {
        if (ctl.signal.aborted) return
        setError(e)
        setDone(`${path}#${n}`)
      })
    return () => ctl.abort()
  }, [path, n])
  const reload = useCallback(() => setN((x) => x + 1), [])
  return { data, error, loading: key !== '' && done !== key, reload }
}

/** Runs a mutation with busy state and a toast on error; returns the result or undefined. */
export function useAction() {
  const { t } = useI18n()
  const toast = useToast()
  const [busy, setBusy] = useState(false)
  const run = useCallback(
    async <R,>(fn: () => Promise<R>, success?: string): Promise<R | undefined> => {
      setBusy(true)
      try {
        const r = await fn()
        if (success) toast(success)
        // A 204 answer has no body: report success as true so callers can test the result.
        return (r === undefined ? true : r) as R
      } catch (e) {
        if (!(e instanceof ApiError && e.code === 'reauth_required')) toast(errorText(e, t), true)
        return undefined
      } finally {
        setBusy(false)
      }
    },
    [t, toast],
  )
  return { busy, run }
}

export function Loading() {
  const { t } = useI18n()
  return (
    <p className="muted" role="status">
      {t('common.loading')}
    </p>
  )
}

export function ErrorBox({ error, onRetry }: { error: unknown; onRetry?: () => void }) {
  const { t } = useI18n()
  return (
    <div className="notice notice-danger" role="alert">
      {errorText(error, t)}{' '}
      {onRetry && (
        <button className="btn btn-sm" onClick={onRetry}>
          {t('common.retry')}
        </button>
      )}
    </div>
  )
}

export function Empty() {
  const { t } = useI18n()
  return <p className="muted">{t('common.empty')}</p>
}

export function Notice({ kind, children }: { kind?: 'warn' | 'danger' | 'ok'; children: React.ReactNode }) {
  return <div className={kind ? `notice notice-${kind}` : 'notice'}>{children}</div>
}

export function Badge({ tone, children }: { tone?: 'ok' | 'warn' | 'danger' | 'accent'; children: React.ReactNode }) {
  return <span className={tone ? `badge badge-${tone}` : 'badge'}>{children}</span>
}

export function Ltr({ children, mono }: { children: React.ReactNode; mono?: boolean }) {
  return (
    <bdi dir="ltr" className={mono ? 'ltr mono' : 'ltr'}>
      {children}
    </bdi>
  )
}

type FieldProps = {
  label: string
  hint?: string
  error?: string
  children: (id: string, describedBy: string | undefined) => React.ReactNode
}

export function Field({ label, hint, error, children }: FieldProps) {
  const id = useId()
  const hintId = hint || error ? `${id}-hint` : undefined
  return (
    <label className="field" htmlFor={id}>
      <span className="field-label">{label}</span>
      {children(id, hintId)}
      {error ? (
        <span id={hintId} className="field-error">
          {error}
        </span>
      ) : hint ? (
        <span id={hintId} className="field-hint">
          {hint}
        </span>
      ) : null}
    </label>
  )
}

export function TextField(props: {
  label: string
  value: string
  onChange: (v: string) => void
  type?: string
  hint?: string
  required?: boolean
  dir?: 'ltr' | 'rtl' | 'auto'
  autoComplete?: string
  inputMode?: 'text' | 'numeric' | 'email' | 'decimal'
  name?: string
  placeholder?: string
  multiline?: boolean
  maxLength?: number
}) {
  return (
    <Field label={props.label} hint={props.hint}>
      {(id, d) =>
        props.multiline ? (
          <textarea
            id={id}
            aria-describedby={d}
            value={props.value}
            required={props.required}
            dir={props.dir ?? 'auto'}
            name={props.name}
            placeholder={props.placeholder}
            maxLength={props.maxLength}
            onChange={(e) => props.onChange(e.target.value)}
          />
        ) : (
          <input
            id={id}
            aria-describedby={d}
            type={props.type ?? 'text'}
            value={props.value}
            required={props.required}
            dir={props.dir ?? 'auto'}
            autoComplete={props.autoComplete}
            inputMode={props.inputMode}
            name={props.name}
            placeholder={props.placeholder}
            maxLength={props.maxLength}
            onChange={(e) => props.onChange(e.target.value)}
          />
        )
      }
    </Field>
  )
}

export function SelectField(props: {
  label: string
  value: string
  onChange: (v: string) => void
  options: { value: string; label: string }[]
  hint?: string
  name?: string
}) {
  return (
    <Field label={props.label} hint={props.hint}>
      {(id, d) => (
        <select id={id} aria-describedby={d} name={props.name} value={props.value} onChange={(e) => props.onChange(e.target.value)}>
          {props.options.map((o) => (
            <option key={o.value} value={o.value}>
              {o.label}
            </option>
          ))}
        </select>
      )}
    </Field>
  )
}

export function ReasonField({ value, onChange }: { value: string; onChange: (v: string) => void }) {
  const { t } = useI18n()
  return <TextField label={t('common.reason')} hint={t('common.reasonHint')} value={value} onChange={onChange} required name="reason" maxLength={500} />
}

/** A modal using the native <dialog> element (focus trap and Escape handled by the browser). */
export function Modal({ open, title, onClose, children, actions }: {
  open: boolean
  title: string
  onClose: () => void
  children: React.ReactNode
  actions?: React.ReactNode
}) {
  const ref = useRef<HTMLDialogElement>(null)
  const titleId = useId()
  useEffect(() => {
    const d = ref.current
    if (!d) return
    if (open && !d.open) d.showModal()
    if (!open && d.open) d.close()
  }, [open])
  return (
    <dialog ref={ref} aria-labelledby={titleId} onClose={onClose} onCancel={onClose}>
      {open && (
        <>
          <div className="dialog-body">
            <h2 id={titleId}>{title}</h2>
            {children}
          </div>
          {actions && <div className="dialog-actions">{actions}</div>}
        </>
      )}
    </dialog>
  )
}

/** A dialog that asks for a reason (and optional extra fields) before a mutation. */
export function ConfirmWithReason({ open, title, note, confirmLabel, danger, onClose, onConfirm, extra }: {
  open: boolean
  title: string
  note?: React.ReactNode
  confirmLabel?: string
  danger?: boolean
  onClose: () => void
  onConfirm: (reason: string) => Promise<unknown>
  extra?: React.ReactNode
}) {
  const { t } = useI18n()
  const [reason, setReason] = useState('')
  const [busy, setBusy] = useState(false)
  const close = () => {
    setReason('')
    onClose()
  }
  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    setBusy(true)
    try {
      await onConfirm(reason)
      setReason('')
    } finally {
      setBusy(false)
    }
  }
  return (
    <Modal open={open} title={title} onClose={close}>
      <form className="form" onSubmit={submit}>
        {note && <Notice kind="warn">{note}</Notice>}
        {extra}
        <ReasonField value={reason} onChange={setReason} />
        <div className="row">
          <span className="spacer" />
          <button type="button" className="btn" onClick={close}>
            {t('common.cancel')}
          </button>
          <button type="submit" className={danger ? 'btn btn-danger' : 'btn btn-primary'} disabled={busy || reason.trim().length < 3}>
            {confirmLabel ?? t('common.confirm')}
          </button>
        </div>
      </form>
    </Modal>
  )
}

export function Pager({ total, limit, offset, onOffset }: { total: number; limit: number; offset: number; onOffset: (o: number) => void }) {
  const { t, num } = useI18n()
  const pages = Math.max(1, Math.ceil(total / limit))
  const page = Math.floor(offset / limit) + 1
  if (pages <= 1) return <p className="muted small">{t('common.total', { n: num(total) })}</p>
  return (
    <nav className="row" aria-label="pagination">
      <button className="btn btn-sm" disabled={page <= 1} onClick={() => onOffset(offset - limit)}>
        {t('common.previous')}
      </button>
      <span className="small">{t('common.pageOf', { page: num(page), pages: num(pages) })}</span>
      <button className="btn btn-sm" disabled={page >= pages} onClick={() => onOffset(offset + limit)}>
        {t('common.next')}
      </button>
      <span className="muted small">{t('common.total', { n: num(total) })}</span>
    </nav>
  )
}

export function CopyButton({ text }: { text: string }) {
  const { t } = useI18n()
  const toast = useToast()
  return (
    <button
      type="button"
      className="btn btn-sm"
      onClick={() => navigator.clipboard?.writeText(text).then(() => toast(t('common.copied')), () => {})}
    >
      {t('common.copy')}
    </button>
  )
}

export function SearchBox({ onSearch, initial = '' }: { onSearch: (q: string) => void; initial?: string }) {
  const { t } = useI18n()
  const [q, setQ] = useState(initial)
  return (
    <form
      role="search"
      className="row"
      onSubmit={(e) => {
        e.preventDefault()
        onSearch(q.trim())
      }}
    >
      <label className="sr-only" htmlFor="search-q">
        {t('common.search')}
      </label>
      <input id="search-q" type="search" value={q} placeholder={t('common.searchPlaceholder')} onChange={(e) => setQ(e.target.value)} dir="auto" />
      <button className="btn" type="submit">
        {t('common.search')}
      </button>
    </form>
  )
}

export function Stat({ label, value }: { label: string; value: React.ReactNode }) {
  return (
    <div className="stat">
      <div className="stat-value">{value}</div>
      <div className="stat-label">{label}</div>
    </div>
  )
}

/** The panel's two currencies: toman (IRT) and dollars (USD). */
export function CurrencySelect({ value, onChange, label, name = 'currency' }: { value: string; onChange: (v: string) => void; label?: string; name?: string }) {
  const { t } = useI18n()
  return (
    <SelectField label={label ?? t('currency.label')} value={value} onChange={onChange} name={name}
      options={[{ value: 'IRT', label: t('currency.IRT') }, { value: 'USD', label: t('currency.USD') }]} />
  )
}

/**
 * The 2Tell brand (owner's brand pack v4): the full lockup when the configured name is 2Tell, otherwise the infinity
 * mark beside the configured name (the name is a setting). Light and dark artwork follow the page theme in CSS.
 */
export function BrandLogo({ name, full }: { name: string; full?: boolean }) {
  if (full && name.trim().toLowerCase() === '2tell') {
    return (
      <span className="brand-logo">
        {/* eslint-disable-next-line @next/next/no-img-element */}
        <img className="on-light" src="/brand/header-logo-D2-on-light.svg" alt="2Tell" width={154} height={40} />
        {/* eslint-disable-next-line @next/next/no-img-element */}
        <img className="on-dark" src="/brand/header-logo-D2-on-dark.svg" alt="2Tell" width={154} height={40} />
      </span>
    )
  }
  return (
    <span className="brand-logo">
      {/* eslint-disable-next-line @next/next/no-img-element */}
      <img className="on-light brand-mark-img" src="/brand/D2-mark-on-light.svg" alt="" width={48} height={24} />
      {/* eslint-disable-next-line @next/next/no-img-element */}
      <img className="on-dark brand-mark-img" src="/brand/D2-mark-on-dark.svg" alt="" width={48} height={24} />
      <span>{name}</span>
    </span>
  )
}
