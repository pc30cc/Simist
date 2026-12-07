import { redirect } from 'next/navigation'

// The address resellers give out; the form is on the account page (sign-in first if needed).
export default function RedeemPage() {
  redirect('/my#redeem')
}
