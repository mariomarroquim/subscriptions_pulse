# frozen_string_literal: true

# Hits the real PayPal sandbox with the credentials of a sandbox REST app in the PAYPAL_CLIENT_ID and
# PAYPAL_CLIENT_SECRET environment variables (GitHub Actions secrets in CI). Run only these specs with
# `bundle exec rspec --tag live`.
#
# Nothing is stubbed. The sandbox account can't bill subscriptions by API (activating one needs a buyer's approval
# in a browser, or a merchant account that can charge cards), so it has no billed subscriptions and every metric
# is zero.
RSpec.describe SubscriptionsPulse::Processors::Paypal, :live do
  before(:all) do
    client_id = ENV.fetch("PAYPAL_CLIENT_ID", "")
    client_secret = ENV.fetch("PAYPAL_CLIENT_SECRET", "")
    if client_id.empty? || client_secret.empty?
      raise "Set PAYPAL_CLIENT_ID and PAYPAL_CLIENT_SECRET to the credentials of a PayPal sandbox app " \
            "to run the live specs"
    end

    @result = SubscriptionsPulse.calculate(
      paypal: { client_id: client_id, client_secret: client_secret, sandbox: true }
    )[:paypal]
  end

  let(:no_movements) do
    { revenue: {}, customers: { new: 0, expanded: 0, reactivated: 0, churned: 0, contracted: 0 } }
  end

  it "calculates the current month statistics" do
    expect(@result[:current_month]).to eq(no_movements)
  end

  it "calculates the previous month statistics" do
    expect(@result[:previous_month]).to eq(no_movements)
  end
end
