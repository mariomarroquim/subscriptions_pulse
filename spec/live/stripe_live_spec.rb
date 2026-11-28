# frozen_string_literal: true

# Hits the real Stripe API with the test-mode key in the STRIPE_API_KEY environment variable (a GitHub Actions
# secret in CI). Run only these specs with `bundle exec rspec --tag live`.
#
# Nothing is stubbed: a paid subscription and a free trial are created, and the account's segments are classified
# for the run's customers only, so other data in the account (e.g. concurrent runs) can't change the result.
# Metrics without data stay at zero.
RSpec.describe SubscriptionsPulse::Processors::Stripe, :live do
  before(:all) do
    api_key = ENV.fetch("STRIPE_API_KEY", "")
    raise "Set STRIPE_API_KEY to a Stripe test-mode key to run the live specs" unless api_key.match?(/\A(sk|rk)_test_/)

    @fixtures = StripeFixtures.new(api_key)
    @fixtures.create
    segments = SubscriptionsPulse::Processors::Stripe::Processor.new(api_key: api_key).segments
    own_segments = segments.select { @fixtures.customer_ids.include?(it.customer) }
    @result = SubscriptionsPulse::Movements.new(own_segments).by_month(Time.now.utc)
  end

  after(:all) do
    @fixtures&.delete
  end

  it "counts the paid subscription as new in the current month, and the free trial nowhere" do
    expect(@result[:current_month]).to eq(
      revenue: { usd: { new: 1000, expanded: 0, reactivated: 0, churned: 0, contracted: 0 } },
      customers: { new: 1, expanded: 0, reactivated: 0, churned: 0, contracted: 0 }
    )
  end

  it "doesn't change the previous month" do
    expect(@result[:previous_month]).to eq(
      revenue: { usd: { new: 0, expanded: 0, reactivated: 0, churned: 0, contracted: 0 } },
      customers: { new: 0, expanded: 0, reactivated: 0, churned: 0, contracted: 0 }
    )
  end
end
