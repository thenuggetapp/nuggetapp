import { redirect } from 'next/navigation';

export default function OwnerAnalyticsRedirect() {
  redirect('/owner/dashboard');
}
