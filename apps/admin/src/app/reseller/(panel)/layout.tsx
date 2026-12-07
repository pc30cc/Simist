import { SessionProvider } from '@/components/session'
import { Shell } from '@/components/shell'

export default function ResellerLayout({ children }: { children: React.ReactNode }) {
  return (
    <SessionProvider>
      <Shell area="reseller">{children}</Shell>
    </SessionProvider>
  )
}
