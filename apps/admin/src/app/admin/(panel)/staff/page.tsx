'use client'

import { useState } from 'react'
import { api, qs } from '@/lib/api'
import { useI18n } from '@/components/providers'
import { useSession } from '@/components/session'
import { Guard } from '@/components/shell'
import { InviteLinkBox } from '@/components/domain'
import { Badge, ConfirmWithReason, Empty, ErrorBox, Loading, Ltr, Modal, Notice, Pager, ReasonField, SearchBox, SelectField, TextField, useAction, useLoad } from '@/components/ui'

interface Staff {
  id: string
  email: string
  display_name: string
  role: string
  reseller_name: string | null
  status: string
  mfa_enabled: boolean
  locked_until: string | null
  last_login_at: string | null
}

const adminRoles = ['support_readonly', 'support_license_limited', 'finance', 'release_manager', 'super_admin']
type Act = { u: Staff; kind: 'disable' | 'enable' | 'access-link' | 'reset-mfa' | 'unlock' | 'role' }

export default function StaffPage() {
  const { t, date } = useI18n()
  const { session } = useSession()
  const [q, setQ] = useState('')
  const [offset, setOffset] = useState(0)
  const [newOpen, setNewOpen] = useState(false)
  const [act, setAct] = useState<Act | null>(null)
  const [role, setRole] = useState('support_readonly')
  const [link, setLink] = useState('')
  const { run } = useAction()
  const { data, error, loading, reload } = useLoad<{ items: Staff[]; total: number; limit: number; offset: number }>(`/v1/admin/staff${qs({ q, offset })}`)
  const doAct = async (reason: string) => {
    if (!act) return
    const { u, kind } = act
    let r: { invite_url?: string } | undefined
    if (kind === 'disable' || kind === 'enable') r = await run(() => api('PATCH', `/v1/admin/staff/${u.id}`, { status: kind === 'disable' ? 'DISABLED' : 'ACTIVE', reason }), t('common.done'))
    else if (kind === 'role') r = await run(() => api('PATCH', `/v1/admin/staff/${u.id}`, { role, reason }), t('common.done'))
    else r = await run(() => api<{ invite_url?: string }>('POST', `/v1/admin/staff/${u.id}/${kind}`, { reason }), t('common.done'))
    if (r) {
      if (r.invite_url) setLink(r.invite_url)
      setAct(null)
      reload()
    }
  }
  return (
    <Guard perm="staff.manage">
      <div className="page-head">
        <h1>{t('staff.title')}</h1>
        <button className="btn btn-primary" onClick={() => setNewOpen(true)}>{t('staff.new')}</button>
      </div>
      <Notice>{t('auth.noImpersonation')} {t('staff.resellerRolesNote')}</Notice>
      {link && <InviteLinkBox url={link} />}
      <div className="card"><SearchBox onSearch={(v) => { setQ(v); setOffset(0) }} /></div>
      {loading && <Loading />}
      {error ? <ErrorBox error={error} onRetry={reload} /> : null}
      {data && (data.items.length === 0 ? <Empty /> : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>{t('common.name')}</th><th>{t('common.role')}</th><th>{t('common.status')}</th><th>{t('staff.mfa')}</th><th>{t('staff.lastLogin')}</th><th>{t('common.actions')}</th></tr></thead>
            <tbody>
              {data.items.map((u) => (
                <tr key={u.id}>
                  <td>{u.display_name}<div className="small"><Ltr>{u.email}</Ltr></div></td>
                  <td>{t(`roles.${u.role}`)}{u.reseller_name && <div className="small muted">{u.reseller_name}</div>}</td>
                  <td>
                    <Badge tone={u.status === 'ACTIVE' ? 'ok' : u.status === 'DISABLED' ? 'danger' : 'warn'}>{t(`staff.st_${u.status}`)}</Badge>
                    {u.locked_until && new Date(u.locked_until) > new Date() && <div className="small">{t('staff.locked')} {date(u.locked_until)}</div>}
                  </td>
                  <td>{u.mfa_enabled ? <Badge tone="ok">{t('common.yes')}</Badge> : <Badge>{t('common.no')}</Badge>}</td>
                  <td className="nowrap small">{date(u.last_login_at)}</td>
                  <td className="row">
                    {u.id !== session.user.id && u.status === 'ACTIVE' && <button className="btn btn-sm btn-danger" onClick={() => setAct({ u, kind: 'disable' })}>{t('staff.disable')}</button>}
                    {u.status === 'DISABLED' && <button className="btn btn-sm" onClick={() => setAct({ u, kind: 'enable' })}>{t('staff.enable')}</button>}
                    {u.id !== session.user.id && adminRoles.includes(u.role) && <button className="btn btn-sm" onClick={() => { setRole(u.role); setAct({ u, kind: 'role' }) }}>{t('staff.changeRole')}</button>}
                    <button className="btn btn-sm" onClick={() => setAct({ u, kind: 'access-link' })}>{t('staff.accessLink')}</button>
                    {u.mfa_enabled && u.id !== session.user.id && <button className="btn btn-sm" onClick={() => setAct({ u, kind: 'reset-mfa' })}>{t('staff.resetMfa')}</button>}
                    {u.locked_until && <button className="btn btn-sm" onClick={() => setAct({ u, kind: 'unlock' })}>{t('staff.unlock')}</button>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ))}
      {data && <Pager total={data.total} limit={data.limit} offset={data.offset} onOffset={setOffset} />}
      <ConfirmWithReason
        open={act !== null}
        title={act ? `${act.u.display_name}` : ''}
        danger={act?.kind === 'disable' || act?.kind === 'reset-mfa'}
        extra={act?.kind === 'role' ? <SelectField label={t('common.role')} value={role} onChange={setRole} options={adminRoles.map((r) => ({ value: r, label: t(`roles.${r}`) }))} /> : undefined}
        onClose={() => setAct(null)}
        onConfirm={doAct}
      />
      <NewStaff open={newOpen} onClose={() => setNewOpen(false)} onDone={(l) => { setLink(l); setNewOpen(false); reload() }} />
    </Guard>
  )
}

function NewStaff({ open, onClose, onDone }: { open: boolean; onClose: () => void; onDone: (link: string) => void }) {
  const { t } = useI18n()
  const { busy, run } = useAction()
  const [email, setEmail] = useState('')
  const [name, setName] = useState('')
  const [role, setRole] = useState('support_readonly')
  const [reason, setReason] = useState('')
  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    const r = await run(() => api<{ invite_url: string }>('POST', '/v1/admin/staff', { email, display_name: name, role, reason }), t('common.done'))
    if (r) { setEmail(''); setName(''); setReason(''); onDone(r.invite_url) }
  }
  return (
    <Modal open={open} title={t('staff.new')} onClose={onClose}>
      <form className="form" onSubmit={submit}>
        <TextField label={t('common.email')} type="email" value={email} onChange={setEmail} dir="ltr" required name="email" />
        <TextField label={t('common.name')} value={name} onChange={setName} required name="display_name" />
        <SelectField label={t('common.role')} value={role} onChange={setRole} options={adminRoles.map((r) => ({ value: r, label: t(`roles.${r}`) }))} />
        <ReasonField value={reason} onChange={setReason} />
        <div className="row"><span className="spacer" /><button type="button" className="btn" onClick={onClose}>{t('common.cancel')}</button><button className="btn btn-primary" disabled={busy}>{t('common.create')}</button></div>
      </form>
    </Modal>
  )
}
