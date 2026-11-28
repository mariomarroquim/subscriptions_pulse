# Subscriptions Pulse

[![Gem Version](https://img.shields.io/gem/v/subscriptions_pulse)](https://rubygems.org/gems/subscriptions_pulse)

This Ruby gem calculates monthly statistics for your Stripe and PayPal subscriptions. This is a work in progress.

## Instructions

Requires Ruby 4.0 or later. The `stripe` and `paypal-server-sdk` gems are installed as dependencies.

**1 - Add the gem to your Rails application's Gemfile:**

```bash
bundle add subscriptions_pulse
```

**2 - Install the gem by running:**

```bash
bundle install
```

## Usage examples

```ruby
SubscriptionsPulse.calculate(
  stripe: { api_key: "sk_live_..." },
  paypal: { client_id: "...", client_secret: "...", sandbox: false }
)
# => {
#      stripe: {
#        current_month: {
#          revenue: {
#            usd: { new: 1000, expanded: 2000, reactivated: 0, churned: 1000, contracted: 0 }
#          },
#          customers: { new: 1, expanded: 1, reactivated: 0, churned: 1, contracted: 0 }
#        },
#        previous_month: { ... }
#      },
#      paypal: { current_month: { ... }, previous_month: { ... } }
#    }
```

Pass only the payment processors you use (at least one); the result has only those.
Revenue is grouped by currency and comes in the currency's smallest unit, like Stripe's amounts:
`usd: { new: 1000 }` means $10.00 of new monthly recurring revenue.
Only revenue that was billed counts, paid or not: free trials and subscriptions that were never billed don't show up.

- **Stripe:** a restricted API key with read access is enough.
- **PayPal:** use the client ID and secret of a REST app from the PayPal Developer Dashboard.
  Set `sandbox: true` for sandbox credentials; it's optional and defaults to `false` (live).

## Support

You can contact me at [mariomarroquim@gmail.com](mailto:mariomarroquim@gmail.com).
