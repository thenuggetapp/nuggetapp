'use client';

import { useEffect, useState } from 'react';
import { useAuth } from '@/contexts/AuthContext';
import { supabase } from '@/lib/supabase/client';
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from '@/components/ui/card';
import { Button } from '@/components/ui/button';
import { Badge } from '@/components/ui/badge';
import { Skeleton } from '@/components/ui/skeleton';
import {
  Store,
  Ticket,
  TrendingUp,
  PlusCircle,
  ArrowRight,
  DollarSign,
  Users,
  AlertCircle,
  Handshake,
  Search,
} from 'lucide-react';
import Link from 'next/link';
import { useSearchParams } from 'next/navigation';
import { Alert, AlertDescription, AlertTitle } from '@/components/ui/alert';
import { OWNER_PRO_FEATURES, OWNER_PRO_PRICE_SUMMARY, OWNER_PRO_TRIAL_DAYS } from '@/lib/owner-plans';

interface DashboardStats {
  totalRestaurants: number;
  activeCoupons: number;
  subscriptionPlan: string;
  subscriptionStatus: string;
}

// Highest-value Pro benefits to surface on the dashboard upsell
const DASHBOARD_PRO_HIGHLIGHTS = OWNER_PRO_FEATURES.slice(0, 4);

export default function OwnerDashboardPage() {
  const { user, userProfile, loading: authLoading } = useAuth();
  const searchParams = useSearchParams();
  const showWelcome = searchParams?.get('welcome') === 'true';
  const [loading, setLoading] = useState(true);
  const [stats, setStats] = useState<DashboardStats>({
    totalRestaurants: 0,
    activeCoupons: 0,
    subscriptionPlan: 'free',
    subscriptionStatus: 'active',
  });

  useEffect(() => {
    // Wait for auth to complete
    if (authLoading) {
      return;
    }

    // Only fetch data if user exists
    if (user) {
      loadDashboardData();
    } else {
      // No user found, stop loading
      setLoading(false);
    }
  }, [user, authLoading]);

  const loadDashboardData = async () => {
    if (!user) return;

    try {
      const [restaurantsResult, subscriptionResult] = await Promise.all([
        supabase
          .from('restaurant_ownership')
          .select('restaurant_id, restaurants(id, name)')
          .eq('owner_id', user.id),
        supabase
          .from('subscriptions')
          .select('plan_type, status')
          .eq('user_id', user.id)
          .maybeSingle(),
      ]);

      const restaurantIds = (restaurantsResult.data || []).map((r) => r.restaurant_id);

      let activeCoupons = 0;

      if (restaurantIds.length > 0) {
        const couponsResult = await supabase
          .from('coupons')
          .select('id')
          .in('restaurant_id', restaurantIds)
          .eq('active', true)
          .lte('valid_from', new Date().toISOString())
          .gte('valid_to', new Date().toISOString());

        activeCoupons = (couponsResult.data || []).length;
      }

      setStats({
        totalRestaurants: restaurantIds.length,
        activeCoupons,
        subscriptionPlan: subscriptionResult.data?.plan_type || 'free',
        subscriptionStatus: subscriptionResult.data?.status || 'active',
      });
    } catch (error) {
      console.error('Error loading dashboard data:', error);
    } finally {
      setLoading(false);
    }
  };

  // Show loading state while auth is initializing or data is loading
  if (authLoading || loading) {
    return (
      <div className="p-8 space-y-8">
        {/* Header skeleton */}
        <div>
          <Skeleton className="h-9 w-96 mb-2" />
          <Skeleton className="h-5 w-72" />
        </div>

        {/* Stats cards skeleton */}
        <div className="grid grid-cols-1 md:grid-cols-3 gap-6">
          {[1, 2, 3].map((i) => (
            <Card key={i}>
              <CardHeader className="flex flex-row items-center justify-between space-y-0 pb-2">
                <Skeleton className="h-4 w-32" />
                <Skeleton className="h-4 w-4 rounded" />
              </CardHeader>
              <CardContent>
                <Skeleton className="h-8 w-16 mb-2" />
                <Skeleton className="h-3 w-24" />
              </CardContent>
            </Card>
          ))}
        </div>

        {/* Action cards skeleton */}
        <div className="grid grid-cols-1 lg:grid-cols-2 gap-6">
          <Card>
            <CardHeader>
              <Skeleton className="h-6 w-32 mb-2" />
              <Skeleton className="h-4 w-48" />
            </CardHeader>
            <CardContent className="space-y-3">
              {[1, 2, 3].map((i) => (
                <Skeleton key={i} className="h-10 w-full" />
              ))}
            </CardContent>
          </Card>
          <Card>
            <CardHeader>
              <Skeleton className="h-6 w-40 mb-2" />
              <Skeleton className="h-4 w-56" />
            </CardHeader>
            <CardContent>
              <Skeleton className="h-32 w-full" />
            </CardContent>
          </Card>
        </div>
      </div>
    );
  }

  return (
    <div className="p-8 space-y-8">
      {showWelcome && (
        <Alert className="bg-green-50 border-green-200">
          <AlertCircle className="h-4 w-4 text-green-600" />
          <AlertTitle className="text-green-900">Welcome to Nugget Owner Portal!</AlertTitle>
          <AlertDescription className="text-green-700">
            Your account has been created successfully. Get started by adding your first restaurant.
          </AlertDescription>
        </Alert>
      )}

      <div>
        <h1 className="text-3xl font-bold text-slate-900">
          Welcome back, {userProfile?.full_name || 'Owner'}!
        </h1>
        <p className="text-slate-600 mt-2">
          Here's an overview of your restaurant portfolio
        </p>
      </div>

      <div className="grid grid-cols-1 md:grid-cols-3 gap-6">
        <Card>
          <CardHeader className="flex flex-row items-center justify-between space-y-0 pb-2">
            <CardTitle className="text-sm font-medium">Total Restaurants</CardTitle>
            <Store className="h-4 w-4 text-[#8dbf65]" />
          </CardHeader>
          <CardContent>
            <div className="text-2xl font-bold">{stats.totalRestaurants}</div>
            <p className="text-xs text-slate-600 mt-1">Active listings</p>
          </CardContent>
        </Card>

        <Card>
          <CardHeader className="flex flex-row items-center justify-between space-y-0 pb-2">
            <CardTitle className="text-sm font-medium">Active Coupons</CardTitle>
            <Ticket className="h-4 w-4 text-orange-600" />
          </CardHeader>
          <CardContent>
            <div className="text-2xl font-bold">{stats.activeCoupons}</div>
            <p className="text-xs text-slate-600 mt-1">Currently available</p>
          </CardContent>
        </Card>

        <Card>
          <CardHeader className="flex flex-row items-center justify-between space-y-0 pb-2">
            <CardTitle className="text-sm font-medium">Subscription</CardTitle>
            <DollarSign className="h-4 w-4 text-green-600" />
          </CardHeader>
          <CardContent>
            <div className="text-2xl font-bold capitalize">{stats.subscriptionPlan}</div>
            <Badge
              className={`mt-1 ${
                stats.subscriptionStatus === 'active'
                  ? 'bg-green-100 text-green-800'
                  : 'bg-slate-100 text-slate-800'
              }`}
            >
              {stats.subscriptionStatus}
            </Badge>
          </CardContent>
        </Card>
      </div>

      {stats.totalRestaurants === 0 ? (
        <Card className="bg-[#101729] text-white">
          <CardHeader>
            <CardTitle className="text-white text-2xl">Get Started with Your First Restaurant</CardTitle>
            <CardDescription className="text-white/90">
              Add your restaurant to start reaching more families and growing your business
            </CardDescription>
          </CardHeader>
          <CardContent className="space-y-4">
            <div className="grid grid-cols-1 md:grid-cols-3 gap-4">
              <div className="bg-white/10 backdrop-blur-sm rounded-lg p-4">
                <div className="w-10 h-10 bg-white/20 rounded-lg flex items-center justify-center mb-3">
                  <Store className="h-5 w-5 text-white" />
                </div>
                <h3 className="font-semibold mb-1">Add Details</h3>
                <p className="text-sm text-white/80">Enter your restaurant information and photos</p>
              </div>
              <div className="bg-white/10 backdrop-blur-sm rounded-lg p-4">
                <div className="w-10 h-10 bg-white/20 rounded-lg flex items-center justify-center mb-3">
                  <Users className="h-5 w-5 text-white" />
                </div>
                <h3 className="font-semibold mb-1">Reach Families</h3>
                <p className="text-sm text-white/80">Attract more family diners, increase loyalty and boost revenue</p>
              </div>
              <div className="bg-white/10 backdrop-blur-sm rounded-lg p-4">
                <div className="w-10 h-10 bg-white/20 rounded-lg flex items-center justify-center mb-3">
                  <Search className="h-5 w-5 text-white" />
                </div>
                <h3 className="font-semibold mb-1">Get Discovered</h3>
                <p className="text-sm text-white/80">Show up when local families search for a place to eat</p>
              </div>
            </div>
            <Link href="/owner/restaurants/new">
              <Button size="lg" className="bg-white text-[#101729] hover:bg-slate-50">
                <PlusCircle className="mr-2 h-5 w-5" />
                Add Your First Restaurant
              </Button>
            </Link>
          </CardContent>
        </Card>
      ) : (
        <>
          <div className="grid grid-cols-1 lg:grid-cols-2 gap-6">
            <Card>
              <CardHeader>
                <CardTitle>Quick Actions</CardTitle>
                <CardDescription>Common tasks to manage your restaurants</CardDescription>
              </CardHeader>
              <CardContent className="space-y-3">
                <Link href="/owner/restaurants/new">
                  <Button variant="outline" className="w-full justify-between">
                    <div className="flex items-center">
                      <PlusCircle className="mr-2 h-4 w-4" />
                      Add New Restaurant
                    </div>
                    <ArrowRight className="h-4 w-4" />
                  </Button>
                </Link>
                <Link href="/owner/coupons">
                  <Button variant="outline" className="w-full justify-between">
                    <div className="flex items-center">
                      <Ticket className="mr-2 h-4 w-4" />
                      Create Coupon
                    </div>
                    <ArrowRight className="h-4 w-4" />
                  </Button>
                </Link>
                <Link href="/owner/restaurants">
                  <Button variant="outline" className="w-full justify-between">
                    <div className="flex items-center">
                      <Store className="mr-2 h-4 w-4" />
                      Manage My Restaurants
                    </div>
                    <ArrowRight className="h-4 w-4" />
                  </Button>
                </Link>
                {stats.subscriptionPlan === 'free' && (
                  <Link href="/owner/marketing">
                    <Button
                      variant="outline"
                      className="w-full justify-between border-[#8dbf65] text-[#8dbf65] hover:bg-[#8dbf65] hover:text-white"
                    >
                      <div className="flex items-center">
                        <TrendingUp className="mr-2 h-4 w-4" />
                        Upgrade to Pro
                      </div>
                      <ArrowRight className="h-4 w-4" />
                    </Button>
                  </Link>
                )}
              </CardContent>
            </Card>

            {stats.subscriptionPlan === 'free' && (
              <Card className="bg-gradient-to-br from-slate-900 to-slate-800 text-white">
                <CardHeader>
                  <CardTitle className="text-white">Nugget Pro</CardTitle>
                  <CardDescription className="text-white/80">
                    More ways to reach local families · Founding Partner pricing
                  </CardDescription>
                </CardHeader>
                <CardContent className="space-y-4">
                  <ul className="space-y-2">
                    {DASHBOARD_PRO_HIGHLIGHTS.map((feature) => (
                      <li key={feature.label} className="flex items-start">
                        <div className="w-5 h-5 rounded-full bg-[#8dbf65] flex items-center justify-center mr-2 mt-0.5 flex-shrink-0">
                          <span className="text-xs">✓</span>
                        </div>
                        <span className="text-sm">{feature.label}</span>
                      </li>
                    ))}
                  </ul>
                  <p className="text-sm text-white/80">
                    {OWNER_PRO_PRICE_SUMMARY} · {OWNER_PRO_TRIAL_DAYS}-day free trial
                  </p>
                  <Link href="/owner/marketing">
                    <Button size="lg" className="w-full bg-[#8dbf65] hover:bg-[#7aaa56]">
                      See Pro plans
                      <ArrowRight className="ml-2 h-5 w-5" />
                    </Button>
                  </Link>
                </CardContent>
              </Card>
            )}
          </div>

          <Card>
            <CardContent className="p-6 flex flex-col sm:flex-row sm:items-center justify-between gap-4">
              <div className="flex items-start gap-4">
                <div className="w-10 h-10 bg-slate-100 rounded-lg flex items-center justify-center flex-shrink-0">
                  <Handshake className="h-5 w-5 text-slate-700" />
                </div>
                <div>
                  <h3 className="font-semibold text-slate-900">Need more hands-on help?</h3>
                  <p className="text-sm text-slate-600 mt-1">
                    Explore Nugget Partner Services, from family space diagnostics to menu
                    consultations.
                  </p>
                </div>
              </div>
              <Link href="/owner/marketing#partner-services" className="flex-shrink-0">
                <Button variant="outline">
                  Explore Partner Services
                  <ArrowRight className="ml-2 h-4 w-4" />
                </Button>
              </Link>
            </CardContent>
          </Card>
        </>
      )}
    </div>
  );
}
