# frozen_string_literal: true

# Hits the real Stripe API with the test-mode key in the STRIPE_API_KEY environment variable (a GitHub Actions
# secret in CI). Run only these specs with `bundle exec rspec --tag live`.
#
# Nothing is stubbed: the statistics are calculated before and after creating a paid subscription and a free trial,
# and the difference must be one new customer and its revenue. Metrics without data stay at zero.
RSpec.describe SubscriptionsPulse::Processors::Stripe, :live do
  before(:all) do
    api_key = ENV.fetch("STRIPE_API_KEY", "")
    raise "Set STRIPE_API_KEY to a Stripe test-mode key to run the live specs" unless api_key.match?(/\A(sk|rk)_test_/)

    calculate = -> { SubscriptionsPulse.calculate(stripe: { api_key: api_key })[:stripe] }
    @before = calculate.call
    @fixtures = StripeFixtures.new(api_key)
    @fixtures.create
    @after = calculate.call
  end

  after(:all) do
    @fixtures&.delete
  end

  def change(month)
    before = @before[month]
    after = @after[month]
    {
      revenue: after[:revenue].to_h do |currency, amounts|
        [currency, amounts.to_h { |type, amount| [type, amount - before[:revenue].dig(currency, type).to_i] }]
      end,
      customers: after[:customers].to_h { |type, count| [type, count - before[:customers][type]] }
    }
  end

  it "counts the paid subscription as new in the current month, and the free trial nowhere" do
    expect(change(:current_month)).to eq(
      revenue: { usd: { new: 1000, expanded: 0, reactivated: 0, churned: 0, contracted: 0 } },
      customers: { new: 1, expanded: 0, reactivated: 0, churned: 0, contracted: 0 }
    )
  end

  it "doesn't change the previous month" do
    expect(change(:previous_month)).to eq(
      revenue: { usd: { new: 0, expanded: 0, reactivated: 0, churned: 0, contracted: 0 } },
      customers: { new: 0, expanded: 0, reactivated: 0, churned: 0, contracted: 0 }
    )
  end
end
