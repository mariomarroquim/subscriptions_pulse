# Subscriptions Pulse

This Ruby gem calculates monthly statistics for your Stripe and PayPal subscriptions. This is a work in progress.

## Instructions

Requires Ruby 4.0 or later. The `stripe` gem is installed as a dependency.

**1 - Add the gem to your Rails application's Gemfile:**

```bash
bundle add subscriptions_pulse
```

**2 - Install the gem by running:**

```bash
bundle install
```

## Usage examples

Only Stripe is supported for now; PayPal is coming soon.

```ruby
SubscriptionsPulse.calculate(stripe: { api_key: "sk_live_..." })
# => {
#      stripe: {
#        current_month: {
#          revenue: {
#            usd: { new: 1000, expanded: 2000, reactivated: 0, churned: 1000, contracted: 0 }
#          },
#          customers: { new: 1, expanded: 1, reactivated: 0, churned: 1, contracted: 0 }
#        },
#        previous_month: { ... }
#      }
#    }
```

Revenue is grouped by currency and comes in the currency's smallest unit, like Stripe's amounts: `usd: { new: 1000 }` means $10.00 of new monthly recurring revenue. A restricted API key with read access is enough.

## Support

You can contact me at [mariomarroquim@gmail.com](mailto:mariomarroquim@gmail.com).
