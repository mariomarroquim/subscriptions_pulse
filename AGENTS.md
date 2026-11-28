# Subscriptions Pulse

Subscriptions Pulse is a Ruby gem that calculates monthly statistics for Stripe and PayPal subscriptions. This is a work in progress.

## Project details

### Functionality

Both Stripe and PayPal are implemented.

The gem calculates the following monthly statistics by payment processor and month (current and previous):
- New, expanded, reactivated, churned, and contracted monthly revenue, grouped by currency
  (integer amounts in each currency's smallest unit, e.g. cents, like Stripe's).
- New, expanded, reactivated, churned, and contracted monthly customers (quantities as integers).

### Ruby API

`SubscriptionsPulse.calculate(input)` returns the statistics.
Credentials come only from the input;
the gem never reads environment variables (`STRIPE_API_KEY`, `PAYPAL_CLIENT_ID`, and `PAYPAL_CLIENT_SECRET` are only for the live specs during development).

**1. The input should be a Hash like this:**

```
{
  stripe: {
    api_key: "sk_test_...",
    (...)
  },
  paypal: {
    client_id: "...",
    client_secret: "...",
    sandbox: false # optional, true for sandbox credentials
  },
  (...)
}
```

**2. The output should be a Hash like this:**

```
{
  stripe: {
    current_month: {
      revenue: {
        usd: { new: 0, expanded: 0, reactivated: 0, churned: 0, contracted: 0 },
        (...)
      },
      customers: {
        new: 0, expanded: 0, reactivated: 0, churned: 0, contracted: 0
      }
    },
    (...)
  },
  (...)
}
```

### Metrics

For each customer, the monthly recurring revenue (MRR) at the start of the month is compared with the MRR at its end (now, for the current month).
Months are in UTC.

- **New:** no MRR at the start, MRR at the end, and no MRR ever before the month.
- **Reactivated:** no MRR at the start, MRR at the end, and some MRR before the month.
- **Expanded / contracted:** MRR at both ends, higher / lower at the end; revenue is the difference.
- **Churned:** MRR at the start, none at the end; revenue is the MRR lost.

Only billed revenue counts, whether it was paid, refunded, or the subscription was later cancelled or paused.
Processors read subscriptions of every status,
but MRR comes only from billing records (finalized Stripe invoices, PayPal payments that weren't declined),
so never-billed subscriptions (free trials, Stripe drafts and `incomplete_expired`, PayPal `APPROVAL_PENDING` and `APPROVED`) reach no metric.
Each customer lands in at most one metric per month and currency,
comparing all of its subscriptions together (moving to a bigger subscription is expanded, not churned and new);
customers without a change in MRR land in none.

Revenue is grouped by currency (lowercase symbols, e.g. `:usd`), with integer amounts in each currency's smallest unit (e.g. cents), rounded after summing.
Only currencies with recurring revenue appear, and an account without any returns `revenue: {}`.
Amounts in different currencies can't be compared, so a customer is classified separately in each of its currencies;
customer counts add those up (a customer switching from USD to EUR counts as churned and new).

### How Stripe MRR is calculated

MRR history is rebuilt from billed invoices (`open`, `paid`, or `uncollectible`; not `draft` or `void`),
because Stripe keeps them for good while events expire after 30 days:

- Each subscription line adds its price's monthly amount to the customer during the line's period (`[start, end)`).
- Invoiced proration lines add or remove the prorated price from the time of the change.
  Prorations still pending (not invoiced yet) don't count until they're billed, usually at the next renewal.
- Everything a subscription contributes stops at its `ended_at`.
- Lines with a zero amount (trials) and lines without a recurring price (one-off items) are ignored.
- Amounts come from the price's unit amount times the quantity;
  for prices without one (tiered), the line amount is used, and their prorations are ignored.
  Discounts and taxes aren't considered.
- Prices are normalized to a month: yearly divided by 12, weekly times 52/12, daily times 365/12, and divided by `interval_count`.
- Prices come from the recurring price list; inline prices (created with `price_data`) are hidden from it, so they're retrieved one by one.

Every request is paginated (100 per page) and retried on rate limits and connection errors with exponential backoff (up to 5 retries);
other Stripe errors propagate.
`SubscriptionsPulse::Error` is raised for a missing API key, an unsupported payment processor, or an input without any payment processor.

### How PayPal MRR is calculated

MRR history is rebuilt from each subscription's payments and its plan's billing cycles:

- Subscriptions of every listable status are read (`ACTIVE`, `SUSPENDED`, `CANCELLED`, `EXPIRED`); PayPal never lists unapproved ones.
- Each payment that wasn't declined adds its amount, without taxes, shipping, or the setup fee,
  during the next paid cycle of the plan (free trial cycles are skipped).
  A payment more than a cycle late (e.g. after a suspension) restarts the schedule.
- Changes apply from the next cycle, as PayPal bills them.
  Everything stops at the `status_update_time` of `CANCELLED`, `SUSPENDED`, or `EXPIRED` subscriptions.
- The customer is the subscriber's `payer_id`, or else their email, or else the subscription ID.
- Amounts are normalized to a month like Stripe's, in the currency's smallest unit
  (JPY has no decimals; HUF and TWD are in hundredths, as Stripe counts them, though PayPal formats them without decimals).
- Per-subscription plan overrides aren't considered.

Subscriptions are paginated (20 per page); payment ranges with more than one page are split in two.
Requests are retried on 429, 5xx, and connection errors (up to 5 retries).
`sandbox: true` uses the sandbox; the default is live.

### Architecture

Payment processors only turn their data into MRR segments; everything else is processor-independent.

- `lib/subscriptions_pulse.rb`: `SubscriptionsPulse.calculate` and the `PROCESSORS` registry
  (`stripe: Processors::Stripe::Processor`, `paypal: Processors::Paypal::Processor`).
  It raises `SubscriptionsPulse::Error` without any processor in the input.
  For each processor in the input (and only those), it builds the processor with its options, gets its segments, and passes them to `Movements`.
- `lib/subscriptions_pulse/segment.rb`: `Segment`, the contract between processors and the rest of the gem:
  a customer ID, a currency, a `[starts_at, ends_at)` interval in Unix time, and a Rational monthly amount in the currency's smallest unit
  (negative to remove MRR).
- `lib/subscriptions_pulse/movements.rb`: `Movements`, classifies customers from segments for the current and previous months.
- `lib/subscriptions_pulse/processors/stripe.rb`: everything Stripe, and the only file that requires the `stripe` gem.
  `Processors::Stripe::Processor` fetches prices, subscriptions, and billed invoices;
  `Processors::Stripe::Segments` turns invoice lines into segments;
  `Processors::Stripe.with_retries` retries rate-limited requests (also used by the live specs).
- `lib/subscriptions_pulse/processors/paypal.rb`: everything PayPal, and the only file that requires `paypal-server-sdk`
  (and `base64`, which it needs on Ruby 4.0).
  `Processor` fetches the data, `Schedule` walks a plan's billing cycles,
  `Segments` turns payments into segments, and `Paypal.with_retries` retries requests.
- `sig/subscriptions_pulse.rbs`: RBS signatures, including the `_Processor` interface.

### Tests

`bundle exec rspec` runs both kinds of specs, locally and in CI
(`.github/workflows/main.yml` runs `bundle exec rake` with the `STRIPE_API_KEY`, `PAYPAL_CLIENT_ID`, and `PAYPAL_CLIENT_SECRET` repository secrets):

- `spec/subscriptions_pulse_spec.rb`: `SubscriptionsPulse.calculate`, with a mocked processor returning segments;
  covers calculating only the processors in the input, an input without any, and unsupported processors.
- `spec/subscriptions_pulse/movements_spec.rb`: `Movements` on plain segments, independent of any processor.
- `spec/subscriptions_pulse/processors/stripe_spec.rb`: the Stripe processor with a mocked Stripe client and a fake API key;
  covers every metric, invoiced prorations, ended and lapsed subscriptions, invoice statuses (paid, open, uncollectible, draft, void),
  trials, one metric per customer, normalization, rounding, currencies, inline prices, pagination, and retries.
- `spec/live/stripe_live_spec.rb`: tagged `:live`; hits Stripe with the test-mode key in `STRIPE_API_KEY` and fails without one.
  Takes about 15 seconds.
  Creates a paid subscription and a free trial, classifies only their customers' segments (so other data can't interfere),
  and expects one new customer ($10.00) in the current month.
- `spec/subscriptions_pulse/processors/paypal_spec.rb`: the PayPal processor with a mocked subscriptions controller and fake credentials;
  covers every metric, trials, setup fees, taxes and shipping, payment statuses, tiered plans,
  unapproved and ended subscriptions, one metric per customer, normalization, currencies, pagination, retries, and environments.
- `spec/live/paypal_live_spec.rb`: tagged `:live`; hits the PayPal sandbox with `PAYPAL_CLIENT_ID` and `PAYPAL_CLIENT_SECRET` and fails without them.
  Takes a few seconds.
  Expects every metric to be zero, since the sandbox can't bill subscriptions by API.
- `spec/support/stripe_fixtures.rb`: creates the live Stripe data (a product, and two customers with inline-price subscriptions, one in a free trial),
  and deletes the customers and the product at the end, even when the specs fail.
  Creations use idempotency keys and tag every object, and each run first deletes tagged leftovers older than an hour (e.g. of killed runs).

Live specs run against the real accounts without stubbing anything; metrics without data are expected to be zero.
Mocked specs stub only the SDK clients and cover the calculations in depth.

### Commands

- `bin/console`: IRB with the gem loaded.
- `bin/setup`: install dependencies.
- `bundle exec rake install`: install locally.
- `bundle exec rake release`: tag, push, and publish to RubyGems (bump `lib/subscriptions_pulse/version.rb` first).
- `bundle exec rake`: default task, runs specs and then RuboCop.
- `bundle exec rspec --only-failures`: rerun failures (status is kept in `.rspec_status`).
- `bundle exec rspec spec/file:15`: run a single example by file and line.
- `bundle exec rspec`: run the test suite, including the live specs
  (needs a test-mode `STRIPE_API_KEY` and PayPal sandbox `PAYPAL_CLIENT_ID` and `PAYPAL_CLIENT_SECRET`).
- `bundle exec rspec --tag live` / `--tag ~live`: run only / skip the live Stripe and PayPal specs.
- `bundle exec rubocop` (`-a` to autocorrect): lint.

### Constraints

- **Packaging:** the gem ships only git-tracked files, so commit new `lib/` files before releasing.
- **Changes:** record user-facing changes in `CHANGELOG.md`.

## Conventions

- Don't add any new dependencies without asking first.
- Don't remove default comments generated by templates.
- If the code changes, sync both `AGENTS.md` and `README.md` as well.
- Keep lines in MD files under 160 chars long, with natural line breaks.
  No words should be left alone on a line, and no inline code should be split across lines.
- Run `bundle exec rspec` to check for errors before every commit.
- Don't commit or push changes unless explicitly required.
- This project only uses the `main` branch; commit and push to it when required.
