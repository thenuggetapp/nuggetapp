export type BillingInterval = 'quarterly' | 'annual';

export const OWNER_PRO_TRIAL_DAYS = 30;

export const OWNER_PRO_PRICES: Record<
  BillingInterval,
  { amount: number; unit: string; label: string }
> = {
  quarterly: { amount: 15, unit: 'quarter', label: 'Quarterly' },
  annual: { amount: 50, unit: 'year', label: 'Annual' },
};

export const OWNER_PRO_ANNUAL_SAVINGS =
  OWNER_PRO_PRICES.quarterly.amount * 4 - OWNER_PRO_PRICES.annual.amount;

export const OWNER_PRO_PRICE_SUMMARY = `$${OWNER_PRO_PRICES.quarterly.amount}/${OWNER_PRO_PRICES.quarterly.unit} or $${OWNER_PRO_PRICES.annual.amount}/${OWNER_PRO_PRICES.annual.unit}`;

export interface PlanFeature {
  label: string;
  detail?: string;
}

export const OWNER_FREE_FEATURES: PlanFeature[] = [
  { label: 'Basic restaurant listing' },
  { label: 'Up to 5 restaurant photos' },
  { label: 'Standard search placement' },
  { label: 'Email support' },
];

export const OWNER_PRO_FEATURES: PlanFeature[] = [
  { label: 'Enhanced visibility in Nugget search' },
  { label: 'Featured Nugget Pro badge' },
  { label: 'Unlimited restaurant photos' },
  { label: 'Promote your family-friendly events to Nugget families' },
  { label: 'Coupons & deals management' },
  {
    label: 'Family-friendly restaurant toolkit',
    detail: "Checklists, kids' menu best practices and what parents look for before booking",
  },
  { label: 'Quarterly Nugget Family Trends Brief' },
  { label: 'Priority support' },
];

export const OWNER_PARTNER_SERVICES: PlanFeature[] = [
  {
    label: 'Restaurant concierge',
    detail: 'Hands-on help getting your listing and family offering set up',
  },
  {
    label: 'Family space diagnostic',
    detail: 'A Nugget expert evaluates your space and gives personalized recommendations',
  },
  {
    label: 'Menu consultation',
    detail: "A review of your kids' and family menu",
  },
  {
    label: 'Local Heroes event co-hosting',
    detail: 'Develop and co-host a family event with Nugget',
  },
];

export const OWNER_PRO_BILLING_STEPS: { when: string; title: string; detail: string }[] = [
  {
    when: `Days 1–${OWNER_PRO_TRIAL_DAYS}`,
    title: 'Free trial',
    detail:
      "Add a card to start, but you won't be charged. Cancel during the trial and you pay nothing.",
  },
  {
    when: `Day ${OWNER_PRO_TRIAL_DAYS}`,
    title: 'First charge',
    detail: `$${OWNER_PRO_PRICES.quarterly.amount} for the quarter, or $${OWNER_PRO_PRICES.annual.amount} for the year.`,
  },
  {
    when: 'If you cancel later',
    title: "Your plan won't renew",
    detail:
      "You keep Pro access until the end of the period you've paid for. We don't offer partial refunds.",
  },
];
