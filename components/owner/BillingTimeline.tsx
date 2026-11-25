import { OWNER_PRO_BILLING_STEPS } from '@/lib/owner-plans';

export function BillingTimeline() {
  return (
    <ol className="grid grid-cols-1 md:grid-cols-3 gap-4">
      {OWNER_PRO_BILLING_STEPS.map((step, index) => (
        <li key={step.when} className="rounded-lg border border-slate-200 bg-white p-4">
          <div className="flex items-center gap-2">
            <span className="flex h-6 w-6 items-center justify-center rounded-full bg-[#8dbf65] text-xs font-semibold text-white">
              {index + 1}
            </span>
            <span className="text-xs font-medium uppercase tracking-wide text-slate-600">
              {step.when}
            </span>
          </div>
          <h3 className="mt-3 font-semibold text-slate-900">{step.title}</h3>
          <p className="mt-1 text-sm text-slate-600">{step.detail}</p>
        </li>
      ))}
    </ol>
  );
}
