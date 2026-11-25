'use client';

import { useState, useEffect } from 'react';
import { useSearchParams } from 'next/navigation';
import { useAuth } from '@/contexts/AuthContext';
import { supabase } from '@/lib/supabase/client';
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from '@/components/ui/card';
import { Button } from '@/components/ui/button';
import { Badge } from '@/components/ui/badge';
import { CreditCard, FileText, AlertCircle, Crown, CheckCircle } from 'lucide-react';
import { Alert, AlertDescription } from '@/components/ui/alert';
import { Subscription } from '@/lib/types/roles';
import { useSubscriptionCheck } from '@/hooks/useSubscriptionCheck';
import { ProPriceOptions } from '@/components/owner/ProPriceOptions';
import { BillingTimeline } from '@/components/owner/BillingTimeline';
import {
  BillingInterval,
  OWNER_FREE_FEATURES,
  OWNER_PRO_FEATURES,
  OWNER_PRO_TRIAL_DAYS,
} from '@/lib/owner-plans';

export default function BillingPage() {
  const { userProfile, refreshProfile } = useAuth();
  const { hasOwnerPro, isLoading: subscriptionLoading } = useSubscriptionCheck();
  const searchParams = useSearchParams();
  const requestedInterval = searchParams?.get('interval');
  const checkoutSuccess = searchParams?.get('success') === 'true';
  const [subscription, setSubscription] = useState<Subscription | null>(null);
  const [interval, setInterval] = useState<BillingInterval>(
    requestedInterval === 'quarterly' ? 'quarterly' : 'annual'
  );
  const [loading, setLoading] = useState(true);
  const [checkoutLoading, setCheckoutLoading] = useState(false);
  const [checkoutError, setCheckoutError] = useState<string | null>(null);

  useEffect(() => {
    if (userProfile) {
      loadSubscriptionData();
    }
  }, [userProfile]);

  // Coming back from a successful Stripe Checkout: the webhook may take a
  // moment to land, so poll briefly rather than showing "Free" right after payment.
  useEffect(() => {
    if (!checkoutSuccess || !userProfile || hasOwnerPro) return;

    let attempts = 0;
    const poll = setInterval(() => {
      attempts += 1;
      loadSubscriptionData();
      if (attempts >= 5) clearInterval(poll);
    }, 2000);

    return () => clearInterval(poll);
  }, [checkoutSuccess, userProfile, hasOwnerPro]);

  const loadSubscriptionData = async () => {
    try {
      if (!userProfile) return;

      const { data: subData } = await supabase
        .from('subscriptions')
        .select('*')
        .eq('user_id', userProfile.id)
        .eq('subscription_type', 'owner_subscription')
        .maybeSingle();

      setSubscription(subData);
    } catch (error) {
      console.error('Error loading subscription:', error);
    } finally {
      setLoading(false);
    }
  };

  const handleUpgrade = async () => {
    try {
      setCheckoutLoading(true);
      setCheckoutError(null);

      const { data: { session } } = await supabase.auth.getSession();
      if (!session) {
        setCheckoutError('Please log in to upgrade.');
        return;
      }

      const response = await fetch(
        `${process.env.NEXT_PUBLIC_SUPABASE_URL}/functions/v1/stripe-checkout`,
        {
          method: 'POST',
          headers: {
            'Authorization': `Bearer ${session.access_token}`,
            'Content-Type': 'application/json',
          },
          body: JSON.stringify({
            planType: 'pro',
            subscriptionType: 'owner_subscription',
            billingInterval: interval,
          }),
        }
      );

      const result = await response.json();

      if (!response.ok) {
        throw new Error(result.error || 'Failed to start checkout');
      }

      if (result.url) {
        window.location.href = result.url;
      }
    } catch (error) {
      console.error('Error upgrading:', error);
      setCheckoutError(
        error instanceof Error ? error.message : 'Failed to start checkout. Please try again.'
      );
    } finally {
      setCheckoutLoading(false);
    }
  };

  const handleCancel = async () => {
    if (!confirm('Are you sure you want to cancel your subscription?')) return;

    try {
      if (!userProfile) return;
      setCheckoutError(null);

      const { data: { session } } = await supabase.auth.getSession();
      if (!session) {
        setCheckoutError('Please log in to manage your subscription.');
        return;
      }

      const response = await fetch(
        `${process.env.NEXT_PUBLIC_SUPABASE_URL}/functions/v1/stripe-cancel-subscription`,
        {
          method: 'POST',
          headers: {
            'Authorization': `Bearer ${session.access_token}`,
            'Content-Type': 'application/json',
          },
          body: JSON.stringify({ subscriptionType: 'owner_subscription' }),
        }
      );

      const result = await response.json();
      if (!response.ok) {
        throw new Error(result.error || 'Failed to cancel subscription');
      }

      await refreshProfile();
      loadSubscriptionData();
    } catch (error) {
      console.error('Error canceling subscription:', error);
      setCheckoutError(
        error instanceof Error ? error.message : 'Failed to cancel subscription. Please try again.'
      );
    }
  };

  const currentPlan = subscription?.plan_tier || 'free';
  const isPro = hasOwnerPro;

  return (
    <div className="p-8 space-y-6 max-w-5xl mx-auto">
      <div>
        <h1 className="text-3xl font-bold text-slate-900">Billing & Subscription</h1>
        <p className="text-slate-600 mt-2">Manage your restaurant owner subscription and billing</p>
      </div>

      {subscription?.cancel_at_period_end && (
        <Alert>
          <AlertCircle className="h-4 w-4" />
          <AlertDescription>
            Your subscription will be cancelled at the end of the current billing period on{' '}
            {subscription.current_period_end
              ? new Date(subscription.current_period_end).toLocaleDateString()
              : 'the end of the period'}
            .
          </AlertDescription>
        </Alert>
      )}

      {checkoutSuccess && !isPro && (
        <Alert className="bg-green-50 border-green-200">
          <AlertCircle className="h-4 w-4 text-green-600" />
          <AlertDescription className="text-green-800">
            Payment received — activating your Pro plan. This can take a few seconds.
          </AlertDescription>
        </Alert>
      )}

      {checkoutError && (
        <Alert variant="destructive">
          <AlertCircle className="h-4 w-4" />
          <AlertDescription>{checkoutError}</AlertDescription>
        </Alert>
      )}

      {!isPro && (
        <Alert>
          <AlertCircle className="h-4 w-4" />
          <AlertDescription>
            You are currently on the <strong>Free Plan</strong>. Try Pro free for {OWNER_PRO_TRIAL_DAYS} days to reach more local families.
          </AlertDescription>
        </Alert>
      )}

      <div className="grid grid-cols-1 md:grid-cols-2 gap-6">
        <Card className={currentPlan === 'free' ? 'border-2 border-primary' : ''}>
          <CardHeader>
            <div className="flex justify-between items-start">
              <div>
                <CardTitle>Free Plan</CardTitle>
                <CardDescription>Get started with basics</CardDescription>
              </div>
              {currentPlan === 'free' && (
                <Badge variant="default">Current Plan</Badge>
              )}
            </div>
            <div className="mt-4">
              <span className="text-3xl font-bold">$0</span>
              <span className="text-slate-600 ml-1">forever</span>
            </div>
          </CardHeader>
          <CardContent>
            <ul className="space-y-2">
              {OWNER_FREE_FEATURES.map(feature => (
                <li key={feature.label} className="flex items-start gap-2">
                  <CheckCircle className="h-5 w-5 text-green-600 mt-0.5 flex-shrink-0" />
                  <span className="text-sm">{feature.label}</span>
                </li>
              ))}
            </ul>
          </CardContent>
        </Card>

        <Card className={isPro ? 'border-2 border-[#8dbf65]' : ''}>
          <CardHeader>
            <div className="flex justify-between items-start">
              <div>
                <CardTitle className="flex items-center gap-2">
                  <Crown className="h-5 w-5 text-[#8dbf65]" />
                  Pro Plan
                </CardTitle>
                <CardDescription>Founding Partner pricing</CardDescription>
              </div>
              {isPro && (
                <Badge className="bg-[#8dbf65] text-white">Current Plan</Badge>
              )}
            </div>
            {!isPro && (
              <div className="mt-4">
                <ProPriceOptions value={interval} onChange={setInterval} />
              </div>
            )}
          </CardHeader>
          <CardContent>
            <ul className="space-y-2 mb-6">
              {OWNER_PRO_FEATURES.map(feature => (
                <li key={feature.label} className="flex items-start gap-2">
                  <CheckCircle className="h-5 w-5 text-green-600 mt-0.5 flex-shrink-0" />
                  <div>
                    <span className="text-sm">{feature.label}</span>
                    {feature.detail && (
                      <p className="text-xs text-slate-500 mt-0.5">{feature.detail}</p>
                    )}
                  </div>
                </li>
              ))}
            </ul>
            {!isPro ? (
              <>
                <Button
                  onClick={handleUpgrade}
                  disabled={checkoutLoading}
                  className="w-full bg-[#8dbf65] hover:bg-[#7aaa56]"
                >
                  {checkoutLoading ? 'Redirecting to checkout…' : `Start ${OWNER_PRO_TRIAL_DAYS}-day free trial`}
                </Button>
                <p className="text-xs text-center text-slate-500 mt-3">
                  {OWNER_PRO_TRIAL_DAYS}-day free trial · Not charged until day {OWNER_PRO_TRIAL_DAYS} · Cancel anytime
                </p>
              </>
            ) : (
              <Button
                onClick={handleCancel}
                variant="outline"
                className="w-full"
                disabled={subscription?.cancel_at_period_end}
              >
                {subscription?.cancel_at_period_end ? 'Cancellation Pending' : 'Cancel Subscription'}
              </Button>
            )}
          </CardContent>
        </Card>
      </div>

      {!isPro && (
        <Card>
          <CardHeader>
            <CardTitle>How billing works</CardTitle>
          </CardHeader>
          <CardContent>
            <BillingTimeline />
          </CardContent>
        </Card>
      )}

      {subscription && isPro && (
        <Card>
          <CardHeader>
            <CardTitle>Subscription Details</CardTitle>
          </CardHeader>
          <CardContent>
            <div className="space-y-4">
              <div className="flex justify-between">
                <span className="text-slate-600">Status</span>
                <Badge>{subscription.status}</Badge>
              </div>
              {subscription.current_period_start && (
                <div className="flex justify-between">
                  <span className="text-slate-600">Current period started</span>
                  <span>{new Date(subscription.current_period_start).toLocaleDateString()}</span>
                </div>
              )}
              {subscription.current_period_end && (
                <div className="flex justify-between">
                  <span className="text-slate-600">Next billing date</span>
                  <span>{new Date(subscription.current_period_end).toLocaleDateString()}</span>
                </div>
              )}
            </div>
          </CardContent>
        </Card>
      )}

      <Card>
        <CardHeader>
          <CardTitle>Payment Method</CardTitle>
          <CardDescription>Manage your payment information</CardDescription>
        </CardHeader>
        <CardContent>
          <div className="text-center py-8 text-slate-600">
            <CreditCard className="h-12 w-12 text-slate-300 mx-auto mb-3" />
            <p>No payment method on file</p>
            <p className="text-sm mt-2">Payment methods are managed through Stripe</p>
          </div>
        </CardContent>
      </Card>

      <Card>
        <CardHeader>
          <CardTitle>Billing History</CardTitle>
          <CardDescription>Your past invoices and receipts</CardDescription>
        </CardHeader>
        <CardContent>
          <div className="text-center py-8 text-slate-600">
            <FileText className="h-12 w-12 text-slate-300 mx-auto mb-3" />
            <p>No billing history</p>
            <p className="text-sm mt-2">Invoices will appear here after your first payment</p>
          </div>
        </CardContent>
      </Card>
    </div>
  );
}
