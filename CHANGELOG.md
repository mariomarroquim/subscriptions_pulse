## [Unreleased]

- Add `SubscriptionsPulse.calculate`, which calculates the new, expanded, reactivated, churned, and contracted revenue and customers of a Stripe account for the current and previous months. Revenue is grouped by currency, in each currency's smallest unit (e.g. cents).
- Declare `stripe` as a runtime dependency so it's installed with the gem.

## [0.1.0] - 2026-11-25

- Initial release
