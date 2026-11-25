'use client';

import { useState } from 'react';
import Link from 'next/link';
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from '@/components/ui/card';
import { Button } from '@/components/ui/button';
import { Badge } from '@/components/ui/badge';
import { Check, Crown, Handshake } from 'lucide-react';
import { ProPriceOptions } from '@/components/owner/ProPriceOptions';
import { BillingTimeline } from '@/components/owner/BillingTimeline';
import {
  BillingInterval,
  OWNER_FREE_FEATURES,
  OWNER_PARTNER_SERVICES,
  OWNER_PRO_FEATURES,
  OWNER_PRO_TRIAL_DAYS,
} from '@/lib/owner-plans';

export default function MarketingPage() {
  const [interval, setInterval] = useState<BillingInterval>('annual');

  return (
    <div className="p-8 space-y-8 max-w-6xl mx-auto">
      <div className="text-center space-y-4">
        <Badge className="bg-[#8dbf65] hover:bg-[#8dbf65]">Pricing</Badge>
        <h1 className="text-4xl font-bold text-slate-900">Nugget Pro</h1>
        <p className="text-xl text-slate-600 max-w-2xl mx-auto">
          More ways to reach local families
        </p>
      </div>

      <div className="grid grid-cols-1 md:grid-cols-2 gap-8">
        <Card className="relative border-2 border-slate-200">
          <CardHeader className="text-center pb-8">
            <CardTitle className="text-2xl">Free Plan</CardTitle>
            <div className="mt-4">
              <span className="text-5xl font-bold">$0</span>
              <span className="text-slate-600 ml-2">forever</span>
            </div>
            <CardDescription className="mt-2">Perfect for getting started</CardDescription>
          </CardHeader>
          <CardContent className="space-y-6">
            <ul className="space-y-3">
              {OWNER_FREE_FEATURES.map((feature) => (
                <li key={feature.label} className="flex items-start gap-3">
                  <Check className="h-5 w-5 text-green-600 mt-0.5 flex-shrink-0" />
                  <span className="text-slate-700">{feature.label}</span>
                </li>
              ))}
            </ul>

            <Button variant="outline" className="w-full" size="lg" disabled>
              Current Plan
            </Button>
          </CardContent>
        </Card>

        <Card className="relative border-2 border-[#8dbf65] shadow-xl">
          <div className="absolute -top-4 left-1/2 transform -translate-x-1/2">
            <Badge className="bg-[#8dbf65] hover:bg-[#8dbf65] px-4 py-1">
              <Crown className="h-3 w-3 mr-1" />
              Founding Partner Pricing
            </Badge>
          </div>
          <CardHeader className="pb-6 bg-gradient-to-br from-[#8dbf65]/5 to-transparent">
            <CardTitle className="text-2xl text-center">Pro Plan</CardTitle>
            <CardDescription className="text-center mt-2">
              Early partner pricing while we build Pro with restaurants like yours
            </CardDescription>
            <div className="mt-4">
              <ProPriceOptions value={interval} onChange={setInterval} />
            </div>
          </CardHeader>
          <CardContent className="space-y-6">
            <ul className="space-y-3">
              <li className="flex items-start gap-3">
                <Check className="h-5 w-5 text-[#8dbf65] mt-0.5 flex-shrink-0" />
                <span className="text-slate-700 font-medium">Everything in Free, plus:</span>
              </li>
              {OWNER_PRO_FEATURES.map((feature) => (
                <li key={feature.label} className="flex items-start gap-3">
                  <Check className="h-5 w-5 text-[#8dbf65] mt-0.5 flex-shrink-0" />
                  <div>
                    <span className="text-slate-700">{feature.label}</span>
                    {feature.detail && (
                      <p className="text-sm text-slate-500 mt-0.5">{feature.detail}</p>
                    )}
                  </div>
                </li>
              ))}
            </ul>

            <Link href={`/owner/billing?interval=${interval}`} className="block">
              <Button className="w-full bg-[#8dbf65] hover:bg-[#7aaa56]" size="lg">
                Start {OWNER_PRO_TRIAL_DAYS}-day free trial
              </Button>
            </Link>

            <p className="text-xs text-center text-slate-500">
              {OWNER_PRO_TRIAL_DAYS}-day free trial · Not charged until day {OWNER_PRO_TRIAL_DAYS} · Cancel anytime
            </p>
          </CardContent>
        </Card>
      </div>

      <section aria-labelledby="how-billing-works" className="space-y-4">
        <h2 id="how-billing-works" className="text-2xl font-semibold text-slate-900">
          How billing works
        </h2>
        <BillingTimeline />
      </section>

      <Card id="partner-services" className="bg-gradient-to-br from-slate-900 to-slate-800 text-white border-0 scroll-mt-8">
        <CardContent className="p-8 space-y-6">
          <div className="flex items-start gap-4">
            <div className="w-10 h-10 bg-white/10 rounded-lg flex items-center justify-center flex-shrink-0">
              <Handshake className="h-5 w-5 text-white" />
            </div>
            <div>
              <h2 className="text-2xl font-semibold">Nugget Partner Services</h2>
              <p className="text-slate-300 mt-1">
                Need more hands-on help? Work directly with a Nugget expert. Services are offered
                separately from Pro.
              </p>
            </div>
          </div>

          <ul className="grid grid-cols-1 md:grid-cols-2 gap-4">
            {OWNER_PARTNER_SERVICES.map((service) => (
              <li key={service.label} className="bg-white/10 rounded-lg p-4">
                <h3 className="font-semibold">{service.label}</h3>
                {service.detail && <p className="text-sm text-slate-300 mt-1">{service.detail}</p>}
              </li>
            ))}
          </ul>

          <Link href="/contact">
            <Button size="lg" className="bg-white text-[#101729] hover:bg-slate-100">
              Ask about Partner Services
            </Button>
          </Link>
        </CardContent>
      </Card>

      <Card>
        <CardHeader>
          <CardTitle>Frequently Asked Questions</CardTitle>
        </CardHeader>
        <CardContent className="space-y-6">
          <div>
            <h4 className="font-semibold text-slate-900 mb-2">Can I cancel anytime?</h4>
            <p className="text-slate-600">
              Yes. Cancel any time and your plan simply won't renew. You keep Pro access until
              the end of the quarter or year you've paid for. We don't offer partial refunds.
            </p>
          </div>
          <div>
            <h4 className="font-semibold text-slate-900 mb-2">How does the free trial work?</h4>
            <p className="text-slate-600">
              Try Pro free for {OWNER_PRO_TRIAL_DAYS} days. You add a card to start, but you
              aren't charged until day {OWNER_PRO_TRIAL_DAYS}. Cancel during the trial and you
              pay nothing.
            </p>
          </div>
          <div>
            <h4 className="font-semibold text-slate-900 mb-2">What is Founding Partner pricing?</h4>
            <p className="text-slate-600">
              It's our early partner rate while we build Pro with restaurants like yours. Prices
              may go up as Pro grows.
            </p>
          </div>
          <div>
            <h4 className="font-semibold text-slate-900 mb-2">Can I upgrade from Free to Pro later?</h4>
            <p className="text-slate-600">
              Absolutely! You can upgrade at any time. All your existing data will be preserved,
              and Pro features will be activated immediately.
            </p>
          </div>
          <div>
            <h4 className="font-semibold text-slate-900 mb-2">Is there a setup fee?</h4>
            <p className="text-slate-600">
              No setup fees, no hidden charges. You only pay the quarterly or annual subscription
              fee.
            </p>
          </div>
        </CardContent>
      </Card>
    </div>
  );
}
