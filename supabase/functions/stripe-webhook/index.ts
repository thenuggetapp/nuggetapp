import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import Stripe from "https://esm.sh/stripe@17.5.0?target=deno";
import { createClient } from "jsr:@supabase/supabase-js@2";

// Handles Stripe subscription lifecycle events and keeps the `subscriptions`
// table in sync. Without this, a successful Stripe payment never updates the
// app's own database, so `useSubscriptionCheck()` keeps reporting the user as
// Free even though they were charged.
//
// Deploy with --no-verify-jwt: Stripe calls this endpoint directly (no
// Supabase auth session), and the Stripe signature check below is what
// verifies the request is genuinely from Stripe instead of Supabase JWT auth.
//
// Required secrets (Supabase Edge Functions → Secrets):
//   STRIPE_SECRET_KEY
//   STRIPE_WEBHOOK_SECRET       <- from the Stripe Dashboard webhook endpoint (starts "whsec_")
//   SUPABASE_URL                (already present in every Supabase project)
//   SUPABASE_SERVICE_ROLE_KEY   (already present in every Supabase project)

type SubscriptionStatus = "active" | "cancelled" | "past_due" | "trialing" | "incomplete";

function mapStripeStatus(status: Stripe.Subscription.Status): SubscriptionStatus {
  switch (status) {
    case "active":
      return "active";
    case "trialing":
      return "trialing";
    case "past_due":
      return "past_due";
    case "canceled":
      return "cancelled";
    default:
      // incomplete, incomplete_expired, unpaid, paused
      return "incomplete";
  }
}

Deno.serve(async (req: Request) => {
  const stripeSecretKey = Deno.env.get("STRIPE_SECRET_KEY");
  const webhookSecret = Deno.env.get("STRIPE_WEBHOOK_SECRET");
  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const supabaseServiceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");

  if (!stripeSecretKey || !webhookSecret || !supabaseUrl || !supabaseServiceKey) {
    console.error("stripe-webhook is missing required secrets");
    return new Response("Server not configured", { status: 500 });
  }

  const stripe = new Stripe(stripeSecretKey, {
    apiVersion: "2025-11-17.clover",
    httpClient: Stripe.createFetchHttpClient(),
  });

  const signature = req.headers.get("stripe-signature");
  const body = await req.text();

  if (!signature) {
    return new Response("Missing stripe-signature header", { status: 400 });
  }

  let event: Stripe.Event;
  try {
    // constructEventAsync (not constructEvent) is required in Deno, which
    // doesn't have Node's synchronous crypto APIs.
    event = await stripe.webhooks.constructEventAsync(body, signature, webhookSecret);
  } catch (err) {
    console.error("Stripe webhook signature verification failed:", err);
    return new Response(`Webhook signature verification failed`, { status: 400 });
  }

  const supabase = createClient(supabaseUrl, supabaseServiceKey);

  // Upserts by (user_id, subscription_type) rather than a single unique
  // constraint, since the exact constraint name on the live `subscriptions`
  // table isn't known to this function.
  async function upsertSubscription(
    userId: string,
    subscriptionType: string,
    fields: Record<string, unknown>
  ) {
    const { data: existing, error: selectError } = await supabase
      .from("subscriptions")
      .select("id")
      .eq("user_id", userId)
      .eq("subscription_type", subscriptionType)
      .maybeSingle();

    if (selectError) {
      console.error("stripe-webhook: failed to look up subscription row", selectError);
      throw selectError;
    }

    if (existing) {
      const { error: updateError } = await supabase
        .from("subscriptions")
        .update(fields)
        .eq("id", existing.id);
      if (updateError) {
        console.error("stripe-webhook: failed to update subscription row", updateError);
        throw updateError;
      }
    } else {
      const { error: insertError } = await supabase
        .from("subscriptions")
        .insert({ user_id: userId, subscription_type: subscriptionType, ...fields });
      if (insertError) {
        console.error("stripe-webhook: failed to insert subscription row", insertError);
        throw insertError;
      }
    }
  }

  try {
    switch (event.type) {
      case "checkout.session.completed": {
        const session = event.data.object as Stripe.Checkout.Session;
        if (session.mode !== "subscription" || !session.subscription) {
          break;
        }

        const userId = session.metadata?.userId;
        const subscriptionType = session.metadata?.subscriptionType;
        if (!userId || !subscriptionType) {
          console.error("stripe-webhook: checkout.session.completed missing metadata", session.id);
          break;
        }

        const subscription = await stripe.subscriptions.retrieve(session.subscription as string);
        const priceId = subscription.items.data[0]?.price?.id ?? null;

        await upsertSubscription(userId, subscriptionType, {
          plan_tier: "pro",
          status: mapStripeStatus(subscription.status),
          stripe_customer_id: subscription.customer as string,
          stripe_subscription_id: subscription.id,
          stripe_price_id: priceId,
          current_period_start: new Date(subscription.current_period_start * 1000).toISOString(),
          current_period_end: new Date(subscription.current_period_end * 1000).toISOString(),
          cancel_at_period_end: subscription.cancel_at_period_end,
          trial_start: subscription.trial_start
            ? new Date(subscription.trial_start * 1000).toISOString()
            : null,
          trial_end: subscription.trial_end
            ? new Date(subscription.trial_end * 1000).toISOString()
            : null,
          updated_at: new Date().toISOString(),
        });
        break;
      }

      case "customer.subscription.updated": {
        const subscription = event.data.object as Stripe.Subscription;
        const userId = subscription.metadata?.userId;
        const subscriptionType = subscription.metadata?.subscriptionType;
        if (!userId || !subscriptionType) {
          console.error(
            "stripe-webhook: customer.subscription.updated missing metadata",
            subscription.id
          );
          break;
        }

        const priceId = subscription.items.data[0]?.price?.id ?? null;

        await upsertSubscription(userId, subscriptionType, {
          plan_tier: "pro",
          status: mapStripeStatus(subscription.status),
          stripe_price_id: priceId,
          current_period_start: new Date(subscription.current_period_start * 1000).toISOString(),
          current_period_end: new Date(subscription.current_period_end * 1000).toISOString(),
          cancel_at_period_end: subscription.cancel_at_period_end,
          trial_start: subscription.trial_start
            ? new Date(subscription.trial_start * 1000).toISOString()
            : null,
          trial_end: subscription.trial_end
            ? new Date(subscription.trial_end * 1000).toISOString()
            : null,
          updated_at: new Date().toISOString(),
        });
        break;
      }

      case "customer.subscription.deleted": {
        const subscription = event.data.object as Stripe.Subscription;
        const userId = subscription.metadata?.userId;
        const subscriptionType = subscription.metadata?.subscriptionType;
        if (!userId || !subscriptionType) {
          console.error(
            "stripe-webhook: customer.subscription.deleted missing metadata",
            subscription.id
          );
          break;
        }

        await upsertSubscription(userId, subscriptionType, {
          plan_tier: "free",
          status: "cancelled",
          cancel_at_period_end: false,
          updated_at: new Date().toISOString(),
        });
        break;
      }

      default:
        // Ignore other event types
        break;
    }
  } catch (err) {
    // Return 500 so Stripe retries delivery
    console.error("stripe-webhook: error handling event", event.type, err);
    return new Response("Webhook handler error", { status: 500 });
  }

  return new Response(JSON.stringify({ received: true }), {
    status: 200,
    headers: { "Content-Type": "application/json" },
  });
});
