import { redirect } from 'next/navigation'

// Old address of the staff sign-in.
export default function OldLogin() {
  redirect('/admin/login')
}
