# Subscriptions Pulse

Subscriptions Pulse is a Ruby gem that calculates monthly statistics for Stripe and PayPal subscriptions. This is a work in progress.

## Project details

### Functionality

Only Stripe is implemented so far; PayPal is coming soon.

The gem calculates the following monthly statistics by payment processor and month (current and previous):
- New, expanded, reactivated, churned, and contracted monthly revenue, grouped by currency (integer amounts in each currency's smallest unit, e.g. cents, like Stripe's).
- New, expanded, reactivated, churned, and contracted monthly customers (quantities as integers).

### Ruby API

`SubscriptionsPulse.calculate(input)` returns the statistics. API keys come only from the input; the gem never reads environment variables (`STRIPE_API_KEY` is only for the live specs during development).

**1. The input should be a Hash like this:**

```
{
  stripe: {
    api_key: "sk_test_...",
    (...)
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

For each customer, the monthly recurring revenue (MRR) at the start of the month is compared with the MRR at its end (now, for the current month). Months are in UTC.

- **New:** no MRR at the start, MRR at the end, and no MRR ever before the month.
- **Reactivated:** no MRR at the start, MRR at the end, and some MRR before the month.
- **Expanded / contracted:** MRR at both ends, higher / lower at the end; revenue is the difference.
- **Churned:** MRR at the start, none at the end; revenue is the MRR lost.

Revenue is grouped by currency (lowercase symbols, e.g. `:usd`), with integer amounts in each currency's smallest unit (e.g. cents), rounded after summing. Only currencies with recurring revenue appear, and an account without any returns `revenue: {}`. Amounts in different currencies can't be compared, so a customer is classified separately in each of its currencies; customer counts add those up (a customer switching from USD to EUR counts as churned and new).

### How Stripe MRR is calculated

MRR history is rebuilt from invoices, because Stripe keeps them for good while events expire after 30 days:

- Each subscription line of a non-void invoice adds its price's monthly amount to the customer during the line's period (`[start, end)`).
- Proration lines (invoiced, or still pending as invoice items) add or remove the prorated price from the time of the change, so upgrades and downgrades count when they happen.
- Everything a subscription contributes stops at its `ended_at`.
- Lines with a zero amount (trials) and lines without a recurring price (one-off items) are ignored.
- Amounts come from the price's unit amount times the quantity; for prices without one (tiered), the line amount is used, and their prorations are ignored. Discounts and taxes aren't considered.
- Prices are normalized to a month: yearly divided by 12, weekly times 52/12, daily times 365/12, and divided by `interval_count`.
- Prices come from the recurring price list; inline prices (created with `price_data`) are hidden from it, so they're retrieved one by one.

Every request is paginated (100 per page) and retried on rate limits and connection errors with exponential backoff (up to 5 retries); other Stripe errors propagate. `SubscriptionsPulse::Error` is raised for a missing API key or an unsupported payment processor.

### Architecture

Payment processors only turn their data into MRR segments; everything else is processor-independent.

- `lib/subscriptions_pulse.rb`: `SubscriptionsPulse.calculate` and the `PROCESSORS` registry (`stripe: Processors::Stripe::Processor`). For each processor in the input, it builds the processor with its options, gets its segments, and passes them to `Movements`.
- `lib/subscriptions_pulse/segment.rb`: `Segment`, the contract between processors and the rest of the gem: a customer ID, a currency, a `[starts_at, ends_at)` interval in Unix time, and a Rational monthly amount in the currency's smallest unit (negative to remove MRR).
- `lib/subscriptions_pulse/movements.rb`: `Movements`, classifies customers from segments for the current and previous months.
- `lib/subscriptions_pulse/processors/stripe.rb`: everything Stripe, and the only file that requires the `stripe` gem. `Processors::Stripe::Processor` fetches prices, subscriptions, invoices, and pending invoice items; `Processors::Stripe::Segments` turns invoice lines and proration items into segments; `Processors::Stripe.with_retries` retries rate-limited requests (also used by the live specs).
- `sig/subscriptions_pulse.rbs`: RBS signatures, including the `_Processor` interface.

### Adding a payment processor

A payment processor is a class that reads the processor's data and returns MRR `Segment`s. It computes no statistics: `Movements` turns the segments into the output for every processor. The Stripe processor (`lib/subscriptions_pulse/processors/stripe.rb`) is the reference implementation.

#### 1. Connect it

- Create `lib/subscriptions_pulse/processors/<name>.rb` and put all of the processor's code in it: SDK calls, pagination, retries, and data mapping. No other file may know about the processor besides the registry.
- Require it in `lib/subscriptions_pulse.rb` and add it to `PROCESSORS`, e.g. `<name>: Processors::<Name>::Processor`. The key is the one used in the input and output hashes (`calculate(<name>: {...})` returns `{ <name>: {...} }`).
- Ask before adding the processor's SDK (or any other gem) as a dependency, and check that it loads on the Ruby version the gem requires.

#### 2. Implement the interface

`Processors::<Name>::Processor` must:

- Take the processor's options from the input hash as keyword arguments, e.g. `initialize(client_id:, client_secret:)`. Credentials come only from these options; never read environment variables.
- Raise `SubscriptionsPulse::Error` for missing or invalid options (an unknown keyword already raises `ArgumentError`).
- Return all MRR `Segment`s of the account from `segments` (no arguments). Return the whole history, not only the last two months: reactivations are detected from revenue before the month.
- Retry rate-limited and transient network errors with backoff, as `Processors::Stripe.with_retries` does, and paginate every list. Let other errors propagate.

```ruby
# frozen_string_literal: true

require "example_sdk" # the processor's SDK

module SubscriptionsPulse
  module Processors
    module Example
      class Processor
        def initialize(client_id:, client_secret:)
          raise Error, "Missing Example credentials" if client_id.to_s.empty? || client_secret.to_s.empty?

          @client = ... # SDK client built from the options
        end

        def segments
          ... # fetch every page of the data, then map it to Segment.new(...)
        end
      end
    end
  end
end
```

#### 3. Produce segments the rest of the gem expects

A `Segment` says "this customer has this much MRR, in this currency, during this interval". `Movements` adds up the segments of each customer and currency at the start and end of each month, so each segment must follow these rules:

- **`customer`:** the customer's ID in the processor (a `String`), the same for all of the customer's segments. Customers are classified independently, so use a stable ID.
- **`currency`:** the ISO code of the amount (e.g. `"usd"`; any case, it's downcased). Never convert between currencies; revenue is grouped by currency in the output.
- **`starts_at` / `ends_at`:** `Integer` Unix timestamps (seconds, UTC) of the half-open interval `[starts_at, ends_at)` when the MRR applies. Usually a billing period; consecutive periods share the boundary. Skip segments with `ends_at <= starts_at`.
- **`mrr`:** a `Rational` monthly amount in the currency's smallest unit (e.g. cents: `1000r` is $10.00/month). Normalize other billing intervals to a month (yearly / 12, weekly × 52 / 12, daily × 365 / 12, divided by the interval count) and keep it `Rational`; `Movements` rounds only the totals.
- **Changes:** to change MRR mid-period (upgrades, downgrades, quantity changes), either split the segment at the change or add a negative segment that removes the old amount and a positive one that adds the new amount from the change on. Overlapping segments are summed, and a negative total counts as zero.
- **Cancellations:** end every segment of a subscription when it ends (cancellation or expiry), even if the paid period goes on; that's when churn is counted.
- **Not MRR:** leave out trials, free periods, one-off charges, refunds, and anything without recurring revenue. Taxes and discounts aren't considered.
- **History:** keep past segments, including the ones of ended subscriptions, so a returning customer counts as reactivated instead of new.

#### 4. What the rest of the gem does with them

- `SubscriptionsPulse.calculate` reads `Time.now` once and gives the processor's segments to `Movements#by_month`, which returns `current_month` (from the start of the month until now) and `previous_month`, both in UTC.
- For each customer and currency, `Movements` compares the summed MRR at the start and end of the month and classifies it as new, reactivated, expanded, contracted, or churned (see Metrics). Revenue is grouped by currency and rounded; customer counts add up all currencies.
- The output shape is the same for every processor, so nothing outside the processor's file needs changing.

#### 5. Test it

- `spec/subscriptions_pulse/processors/<name>_spec.rb`: mock the SDK client (e.g. stub the client's constructor to return `instance_double`s fed with canned API responses), use fake credentials, stub `Time.now`, and call `SubscriptionsPulse.calculate(<name>: {...})[:<name>]`. Cover every metric, billing intervals, mid-period changes, cancellations, ignored data (trials, one-off charges), currencies, pagination, and retries.
- `spec/live/<name>_live_spec.rb`, tagged `:live`, if the processor has a sandbox: read sandbox credentials from environment variables (e.g. `EXAMPLE_CLIENT_ID`, `EXAMPLE_CLIENT_SECRET`), fail when they're missing, create all data at the start and delete it at the end (in `after(:all)`), retry rate-limited requests, and expect exact statistics. Put fixture builders in `spec/support/`. If the sandbox has limitations, work around them in the spec (stubs inside `RSpec::Mocks.with_temporary_scope`), never in the processor. Add the credentials as GitHub Actions secrets and pass them to the `bundle exec rake` step in `.github/workflows/main.yml`.

#### 6. Document it

Add the processor's RBS signatures (it should `include _Processor`), its usage to `README.md` (happy path only), its details (how MRR is derived from its data, limitations, specs) to `AGENTS.md`, and a `CHANGELOG.md` entry.

### Tests

`bundle exec rspec` runs both kinds of specs, locally and in CI (`.github/workflows/main.yml` runs `bundle exec rake` with the `STRIPE_API_KEY` repository secret):

- `spec/subscriptions_pulse_spec.rb`: `SubscriptionsPulse.calculate`, with a mocked processor returning segments.
- `spec/subscriptions_pulse/movements_spec.rb`: `Movements` on plain segments, independent of any processor.
- `spec/subscriptions_pulse/processors/stripe_spec.rb`: the Stripe processor through `SubscriptionsPulse.calculate`, with a mocked Stripe client and a fake API key; covers every metric, prorations, ended subscriptions, trials, void invoices, normalization, rounding, currencies, inline prices, pagination, and retries.
- `spec/live/stripe_live_spec.rb`: tagged `:live`; hits Stripe with the test-mode key in `STRIPE_API_KEY` and fails without one. Takes about 1-2 minutes. Expects one customer per metric in the current month and one new customer in the previous month, all in USD.
- `spec/support/stripe_fixtures.rb`: builds the live data on test clocks, so subscriptions can start in the past: a product, six customers on two clocks, and subscriptions with inline prices. The clocks start 5 days before the previous month, move to the middle of the previous month and then of the current one to make changes, and catch up with now. At the end it deletes the clocks (with their customers, subscriptions, and invoices) and the product. Stripe can't delete prices, but inline ones are hidden and don't block deleting the product.

Production code serves real Stripe accounts only; tests bend its behavior to work around test-mode limitations. Stripe hides test clock objects from account-wide lists, so the live spec wraps the client's list calls to fan out per fixture customer, and it pins `Time.now` to the clocks' time.

### Commands

- `bin/console`: IRB with the gem loaded.
- `bin/setup`: install dependencies.
- `bundle exec rake install`: install locally.
- `bundle exec rake release`: tag, push, and publish to RubyGems (bump `lib/subscriptions_pulse/version.rb` first).
- `bundle exec rake`: default task, runs specs and then RuboCop.
- `bundle exec rspec --only-failures`: rerun failures (status is kept in `.rspec_status`).
- `bundle exec rspec spec/file:15`: run a single example by file and line.
- `bundle exec rspec`: run the test suite, including the live Stripe specs (needs a test-mode `STRIPE_API_KEY`).
- `bundle exec rspec --tag live` / `--tag ~live`: run only / skip the live Stripe specs.
- `bundle exec rubocop` (`-a` to autocorrect): lint.

### Constraints

- **Packaging:** the gem ships only git-tracked files, so commit new `lib/` files before releasing.
- **Changes:** record user-facing changes in `CHANGELOG.md`.

## Conventions

- Don't add any new dependencies without asking first.
- Don't remove default comments generated by templates.
- If the code changes, sync both `AGENTS.md` and `README.md` as well.
- Run `bundle exec rspec` to check for errors before every commit.
- Don't commit or push changes unless explicitly required.
- This project only uses the `main` branch; commit and push to it when required.
