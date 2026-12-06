'use client'

import { useEffect } from 'react'
import { useRouter } from 'next/navigation'
import { api } from '@/lib/api'

export default function Home() {
  const router = useRouter()
  useEffect(() => {
    api<{ state: string; permissions: string[] }>('GET', '/v1/auth/session')
      .then((s) => router.replace(s.state !== 'ACTIVE' ? '/login' : s.permissions.includes('dashboard.view') ? '/dashboard' : '/portal'))
      .catch(() => router.replace('/login'))
  }, [router])
  return null
}
