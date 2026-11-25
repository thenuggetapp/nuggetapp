'use client';

import {
  BillingInterval,
  OWNER_PRO_ANNUAL_SAVINGS,
  OWNER_PRO_PRICES,
} from '@/lib/owner-plans';

interface ProPriceOptionsProps {
  value: BillingInterval;
  onChange: (interval: BillingInterval) => void;
}

export function ProPriceOptions({ value, onChange }: ProPriceOptionsProps) {
  const intervals: BillingInterval[] = ['quarterly', 'annual'];

  return (
    <div role="radiogroup" aria-label="Billing period" className="grid grid-cols-2 gap-3">
      {intervals.map((interval) => {
        const price = OWNER_PRO_PRICES[interval];
        const selected = value === interval;

        return (
          <button
            key={interval}
            type="button"
            role="radio"
            aria-checked={selected}
            onClick={() => onChange(interval)}
            className={`rounded-lg border-2 p-3 text-left transition-colors focus:outline-none focus-visible:ring-2 focus-visible:ring-[#8dbf65] focus-visible:ring-offset-2 ${
              selected
                ? 'border-[#8dbf65] bg-[#8dbf65]/10'
                : 'border-slate-200 bg-white hover:border-slate-300'
            }`}
          >
            <span className="block text-xs font-medium uppercase tracking-wide text-slate-600">
              {price.label}
            </span>
            <span className="mt-1 block">
              <span className="text-2xl font-bold text-slate-900">${price.amount}</span>
              <span className="ml-1 text-sm text-slate-600">/{price.unit}</span>
            </span>
            {interval === 'annual' && (
              <span className="mt-1 block text-xs font-medium text-green-700">
                Best value · save ${OWNER_PRO_ANNUAL_SAVINGS}
              </span>
            )}
          </button>
        );
      })}
    </div>
  );
}
