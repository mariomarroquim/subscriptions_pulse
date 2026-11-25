# Subscriptions Pulse

Subscriptions Pulse is a Ruby gem that calculates monthly statistics for Stripe and PayPal subscriptions. This is a work in progress.

## Project details

### Planned functionality

The gem should calculate the following monthly statistics by payment processor and month (current and previous):
- New, expanded, reactivated, churned, and contracted monthly revenue (formatted amounts as strings).
- New, expanded, reactivated, churned, and contracted monthly customers (quantities as integers).

### Planned Ruby API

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
        new: "0.00", expanded: "0.00", reactivated: "0.00", churned: "0.00", contracted: "0.00"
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

### Commands

- `bin/console`: IRB with the gem loaded.
- `bin/setup`: install dependencies.
- `bundle exec rake install`: install locally.
- `bundle exec rake release`: tag, push, and publish to RubyGems (bump `lib/subscriptions_pulse/version.rb` first).
- `bundle exec rake`: default task, runs specs and then RuboCop.
- `bundle exec rspec --only-failures`: rerun failures (status is kept in `.rspec_status`).
- `bundle exec rspec spec/file:15`: run a single example by file and line.
- `bundle exec rspec`: run the test suite.
- `bundle exec rubocop` (`-a` to autocorrect): lint.

### Constraints

- **Packaging:** the gem ships only git-tracked files, so commit new `lib/` files before releasing.
- **Changes:** record user-facing changes in `CHANGELOG.md`.

## Conventions

- Don't add any new dependencies without asking first.
- If the code changes, sync both `AGENTS.md` and `README.md` as well.
- Run `bundle exec rspec` to check for errors before every commit.
- Don't commit or push changes unless explicitly required.
- This project only uses the `main` branch; commit and push to it when required.
