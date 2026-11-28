## [Unreleased]

- Add `SubscriptionsPulse.calculate`, which calculates the new, expanded, reactivated, churned, and contracted revenue and customers
  of a Stripe account for the current and previous months.
  Revenue is grouped by currency, in each currency's smallest unit (e.g. cents).
- Declare `stripe` as a runtime dependency so it's installed with the gem.
- Add PayPal: `SubscriptionsPulse.calculate(paypal: { client_id: "...", client_secret: "...", sandbox: false })` calculates the same statistics
  from PayPal subscriptions and their payments
  (`sandbox: true` for sandbox credentials; optional, live by default).
- Declare `paypal-server-sdk` and `base64` (which the PayPal SDK needs on Ruby 4.0) as runtime dependencies.
- Count only billed Stripe revenue: draft invoices and pending (not yet invoiced) prorations are no longer counted.
- Return PayPal HUF and TWD revenue in hundredths, like Stripe's, instead of whole units.
- Raise `SubscriptionsPulse::Error` when `SubscriptionsPulse.calculate` gets no payment processor, instead of returning `{}`.

## [0.1.0] - 2026-11-25

- Initial release
