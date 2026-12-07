import { SessionProvider } from '@/components/session'
import { Shell } from '@/components/shell'

export default function AdminLayout({ children }: { children: React.ReactNode }) {
  return (
    <SessionProvider>
      <Shell area="admin">{children}</Shell>
    </SessionProvider>
  )
}
