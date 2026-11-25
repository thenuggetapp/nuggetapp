#!/bin/bash

echo "🚀 Deploying Stripe Edge Functions..."
echo ""

# Check if supabase CLI is installed
if ! command -v supabase &> /dev/null
then
    echo "❌ Supabase CLI is not installed."
    echo "Install it with: brew install supabase/tap/supabase"
    exit 1
fi

echo "✅ Supabase CLI found"
echo ""

# Check if logged in
echo "📝 Checking Supabase login status..."
if ! supabase projects list &> /dev/null
then
    echo "❌ Not logged in to Supabase"
    echo "Please run: supabase login"
    exit 1
fi

echo "✅ Logged in to Supabase"
echo ""

# Link project if not already linked
echo "🔗 Checking project link..."
if [ ! -f ".supabase/project-ref" ]; then
    echo "⚠️  Project not linked. Linking now..."
    supabase link --project-ref bothvdppmqybygdfoqag
fi

echo "✅ Project linked"
echo ""

# Check if secrets are set
echo "🔐 Checking if Stripe secrets are configured..."
echo ""
echo "Please ensure these secrets are set in Supabase Dashboard (Edge Functions → Secrets):"
echo "  - STRIPE_SECRET_KEY"
echo "  - STRIPE_CUSTOMER_PRO_PRICE_ID"
echo "  - STRIPE_OWNER_PRO_QUARTERLY_PRICE_ID   (Owner Pro, \$15/quarter)"
echo "  - STRIPE_OWNER_PRO_ANNUAL_PRICE_ID      (Owner Pro, \$50/year)"
echo "  - STRIPE_WEBHOOK_SECRET                 (from the webhook endpoint in Stripe, starts whsec_)"
echo ""
echo "SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are provided automatically by Supabase."
echo ""
read -p "Have you set these secrets? (y/n) " -n 1 -r
echo
if [[ ! $REPLY =~ ^[Yy]$ ]]
then
    echo ""
    echo "Please set the secrets first:"
    echo "  Option 1: Supabase Dashboard → Edge Functions → Secrets"
    echo "  Option 2: Run these commands:"
    echo "    supabase secrets set STRIPE_SECRET_KEY=sk_test_..."
    echo "    supabase secrets set STRIPE_CUSTOMER_PRO_PRICE_ID=price_..."
    echo "    supabase secrets set STRIPE_OWNER_PRO_QUARTERLY_PRICE_ID=price_..."
    echo "    supabase secrets set STRIPE_OWNER_PRO_ANNUAL_PRICE_ID=price_..."
    echo "    supabase secrets set STRIPE_WEBHOOK_SECRET=whsec_..."
    exit 1
fi

echo ""
echo "📦 Deploying stripe-checkout function..."
supabase functions deploy stripe-checkout --no-verify-jwt

echo ""
echo "📦 Deploying stripe-cancel-subscription function..."
supabase functions deploy stripe-cancel-subscription --no-verify-jwt

echo ""
echo "📦 Deploying stripe-webhook function..."
echo "   (This one MUST be --no-verify-jwt: Stripe calls it directly, with no Supabase auth session.)"
supabase functions deploy stripe-webhook --no-verify-jwt

if [ $? -eq 0 ]; then
    echo ""
    echo "✅ Functions deployed successfully!"
    echo ""
    echo "⚠️  One more step: create the webhook endpoint in Stripe (Developers → Webhooks → Add endpoint):"
    echo "    URL:    https://<your-project-ref>.supabase.co/functions/v1/stripe-webhook"
    echo "    Events: checkout.session.completed, customer.subscription.updated, customer.subscription.deleted"
    echo "   Then copy its 'Signing secret' into STRIPE_WEBHOOK_SECRET and re-run this script."
    echo ""
    echo "🎉 Your Stripe integration is now live!"
    echo ""
    echo "Test it by:"
    echo "  1. Go to /owner/billing (owner plans) or /subscription (customer plans)"
    echo "  2. Click 'Start trial' / 'Upgrade to Pro'"
    echo "  3. You should be redirected to Stripe Checkout"
    echo "  4. After paying with a Stripe test card, you should land back on the app as Pro"
    echo "     within a few seconds (the webhook does this — check its logs if it doesn't)"
    echo ""
else
    echo ""
    echo "❌ Deployment failed. Please check the error above."
    exit 1
fi
