# frozen_string_literal: true

# Hits the real Stripe API with the test-mode key in the STRIPE_API_KEY environment variable (a GitHub Actions
# secret in CI). Takes 1-2 minutes; run only these specs with `bundle exec rspec --tag live`.
#
# The fixtures live on test clocks, which come with two test-mode limitations that the gem itself
# shouldn't know about, so the spec bends its behavior instead:
# - Stripe hides test clock objects from account-wide lists, so the Stripe processor's lists are fanned out per
#   fixture customer (which also keeps other data in the account out of the results).
# - The clocks stop at the time the fixtures were built, so Time.now is pinned to it.
RSpec.describe SubscriptionsPulse::Processors::Stripe, :live do
  before(:all) do
    api_key = ENV.fetch("STRIPE_API_KEY", "")
    raise "Set STRIPE_API_KEY to a Stripe test-mode key to run the live specs" unless api_key.match?(/\A(sk|rk)_test_/)

    @fixtures = StripeFixtures.new(api_key)
    @fixtures.create

    @result = RSpec::Mocks.with_temporary_scope do
      allow(Time).to receive(:now).and_return(@fixtures.now)
      allow(Stripe::StripeClient).to receive(:new).and_wrap_original do |original, *args, **kwargs|
        original.call(*args, **kwargs).tap { scope_lists_to_customers(it, @fixtures.customer_ids) }
      end

      SubscriptionsPulse.calculate(stripe: { api_key: api_key })[:stripe]
    end
  end

  after(:all) do
    @fixtures&.delete
  end

  # Lists that hide test clock objects unless filtered by customer.
  def customer_scoped_lists(client)
    [client.v1.invoices, client.v1.invoice_items, client.v1.subscriptions]
  end

  def scope_lists_to_customers(client, customer_ids)
    customer_scoped_lists(client).each do |service|
      allow(service).to receive(:list).and_wrap_original do |original, params = {}, opts = {}|
        pages = customer_ids.map { original.call(params.merge(customer: it), opts) }
        raise "Too many fixture objects for a single page" if pages.any?(&:has_more)

        Stripe::ListObject.construct_from(object: "list", data: pages.flat_map(&:data).map(&:to_hash), has_more: false)
      end
    end
  end

  it "calculates the current month statistics" do
    expect(@result[:current_month]).to eq(
      revenue: { usd: { new: 1000, expanded: 2000, reactivated: 1000, churned: 1000, contracted: 2000 } },
      customers: { new: 1, expanded: 1, reactivated: 1, churned: 1, contracted: 1 }
    )
  end

  it "calculates the previous month statistics" do
    expect(@result[:previous_month]).to eq(
      revenue: { usd: { new: 1000, expanded: 0, reactivated: 0, churned: 0, contracted: 0 } },
      customers: { new: 1, expanded: 0, reactivated: 0, churned: 0, contracted: 0 }
    )
  end
end
