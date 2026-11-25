import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import Stripe from "https://esm.sh/stripe@17.5.0?target=deno";
import { createClient } from "jsr:@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

Deno.serve(async (req: Request) => {
  // Handle CORS preflight
  if (req.method === "OPTIONS") {
    return new Response(null, { status: 200, headers: corsHeaders });
  }

  try {
    // Get Stripe credentials from environment (Supabase function secrets)
    const stripeSecretKey = Deno.env.get("STRIPE_SECRET_KEY");
    const customerProPriceId = Deno.env.get("STRIPE_CUSTOMER_PRO_PRICE_ID");
    // Owner Pro has two billing intervals ($15/quarter or $50/year), each its own Stripe Price
    const ownerProQuarterlyPriceId = Deno.env.get("STRIPE_OWNER_PRO_QUARTERLY_PRICE_ID");
    const ownerProAnnualPriceId = Deno.env.get("STRIPE_OWNER_PRO_ANNUAL_PRICE_ID");
    // Keep owner Pro's free trial length in one place (mirrors OWNER_PRO_TRIAL_DAYS in lib/owner-plans.ts)
    const OWNER_PRO_TRIAL_DAYS = 30;

    if (!stripeSecretKey) {
      console.error("Stripe secret key not configured");
      return new Response(
        JSON.stringify({ 
          error: "Stripe is not configured. Please contact support.",
          details: "Missing STRIPE_SECRET_KEY"
        }),
        {
          status: 500,
          headers: { ...corsHeaders, "Content-Type": "application/json" }
        }
      );
    }

    if (!customerProPriceId || !ownerProQuarterlyPriceId || !ownerProAnnualPriceId) {
      console.error("Stripe price IDs not configured");
      return new Response(
        JSON.stringify({ 
          error: "Stripe pricing is not configured. Please contact support.",
          details: "Missing price IDs"
        }),
        {
          status: 500,
          headers: { ...corsHeaders, "Content-Type": "application/json" }
        }
      );
    }

    // Initialize Stripe
    const stripe = new Stripe(stripeSecretKey, {
      apiVersion: "2025-11-17.clover",
      httpClient: Stripe.createFetchHttpClient(),
    });

    // Get the authorization header
    const authHeader = req.headers.get("Authorization");
    if (!authHeader) {
      return new Response(
        JSON.stringify({ error: "Missing authorization header" }),
        {
          status: 401,
          headers: { ...corsHeaders, "Content-Type": "application/json" }
        }
      );
    }

    // Create Supabase client with user's token
    const supabaseClient = createClient(
      Deno.env.get("SUPABASE_URL") ?? "",
      Deno.env.get("SUPABASE_ANON_KEY") ?? "",
      {
        global: {
          headers: { Authorization: authHeader },
        },
      }
    );

    // Get the authenticated user
    const { data: { user }, error: authError } = await supabaseClient.auth.getUser();

    if (authError || !user) {
      return new Response(
        JSON.stringify({ error: "Unauthorized" }),
        {
          status: 401,
          headers: { ...corsHeaders, "Content-Type": "application/json" }
        }
      );
    }

    // Parse request body
    const { planType, subscriptionType, billingInterval } = await req.json();

    // Validate plan type
    if (!["pro"].includes(planType)) {
      return new Response(
        JSON.stringify({ error: "Invalid plan type" }),
        {
          status: 400,
          headers: { ...corsHeaders, "Content-Type": "application/json" }
        }
      );
    }

    // Validate subscription type
    if (!["customer_subscription", "owner_subscription"].includes(subscriptionType)) {
      return new Response(
        JSON.stringify({ error: "Invalid subscription type" }),
        {
          status: 400,
          headers: { ...corsHeaders, "Content-Type": "application/json" }
        }
      );
    }

    // Owner Pro requires a billing interval so we know which price to charge
    if (subscriptionType === "owner_subscription" && !["quarterly", "annual"].includes(billingInterval)) {
      return new Response(
        JSON.stringify({ error: "Invalid billing interval. Expected 'quarterly' or 'annual'." }),
        {
          status: 400,
          headers: { ...corsHeaders, "Content-Type": "application/json" }
        }
      );
    }

    // Determine the correct price ID based on subscription type (and, for owners, billing interval)
    const priceId = subscriptionType === "customer_subscription"
      ? customerProPriceId
      : billingInterval === "annual"
        ? ownerProAnnualPriceId
        : ownerProQuarterlyPriceId;

    // Get origin from request headers for redirect URLs
    const origin = req.headers.get("origin") || "https://yourdomain.com";

    // Check if user already has a Stripe customer ID
    let customerId = "";
    const { data: existingSubscription } = await supabaseClient
      .from("subscriptions")
      .select("stripe_customer_id")
      .eq("user_id", user.id)
      .eq("subscription_type", subscriptionType)
      .maybeSingle();

    if (existingSubscription?.stripe_customer_id) {
      customerId = existingSubscription.stripe_customer_id;
    } else {
      // Create new Stripe customer
      const customer = await stripe.customers.create({
        email: user.email,
        metadata: {
          userId: user.id,
          subscriptionType,
        },
      });
      customerId = customer.id;
    }

    // Owner Pro plans come with a free trial; customer Pro does not (unchanged behavior)
    const trialPeriodDays = subscriptionType === "owner_subscription" ? OWNER_PRO_TRIAL_DAYS : undefined;

    // Where to send the user back to after checkout
    const returnPath = subscriptionType === "owner_subscription" ? "/owner/billing" : "/subscription";

    // Metadata on the session AND on subscription_data so the webhook can identify
    // the user/plan from either the checkout session or the subscription object itself
    const metadata: Record<string, string> = { userId: user.id, subscriptionType };
    if (billingInterval) {
      metadata.billingInterval = billingInterval;
    }

    // Create Stripe checkout session
    const session = await stripe.checkout.sessions.create({
      customer: customerId,
      line_items: [
        {
          price: priceId,
          quantity: 1,
        },
      ],
      mode: "subscription",
      success_url: `${origin}${returnPath}?success=true`,
      cancel_url: `${origin}${returnPath}?canceled=true`,
      metadata,
      subscription_data: {
        metadata,
        ...(trialPeriodDays ? { trial_period_days: trialPeriodDays } : {}),
      },
    });

    return new Response(
      JSON.stringify({ url: session.url }),
      {
        status: 200,
        headers: { ...corsHeaders, "Content-Type": "application/json" }
      }
    );

  } catch (error) {
    console.error("Error creating checkout session:", error);
    return new Response(
      JSON.stringify({ 
        error: error.message || "Internal server error",
        details: error.toString()
      }),
      {
        status: 500,
        headers: { ...corsHeaders, "Content-Type": "application/json" }
      }
    );
  }
});

