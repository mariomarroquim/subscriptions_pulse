# frozen_string_literal: true

RSpec.describe SubscriptionsPulse do
  it "has a version number" do
    expect(SubscriptionsPulse::VERSION).not_to be_nil
  end

  it "defines a base error class" do
    expect(SubscriptionsPulse::Error).to be < StandardError
  end

  describe ".calculate" do
    let(:processor) do
      segment = SubscriptionsPulse::Segment.new(
        customer: "cus_1", currency: "usd", starts_at: Time.utc(2026, 11, 5).to_i,
        ends_at: Time.utc(2026, 12, 5).to_i, mrr: 1000r
      )
      instance_double(SubscriptionsPulse::Processors::Stripe::Processor, segments: [segment])
    end

    before do
      allow(Time).to receive(:now).and_return(Time.utc(2026, 11, 20))
      allow(SubscriptionsPulse::Processors::Stripe::Processor).to receive(:new).and_return(processor)
    end

    it "calculates the statistics of each payment processor from its segments" do
      result = described_class.calculate(stripe: { api_key: "sk_test_fake" })

      expect(result).to eq(
        stripe: {
          current_month: {
            revenue: { usd: { new: 1000, expanded: 0, reactivated: 0, churned: 0, contracted: 0 } },
            customers: { new: 1, expanded: 0, reactivated: 0, churned: 0, contracted: 0 }
          },
          previous_month: {
            revenue: { usd: { new: 0, expanded: 0, reactivated: 0, churned: 0, contracted: 0 } },
            customers: { new: 0, expanded: 0, reactivated: 0, churned: 0, contracted: 0 }
          }
        }
      )
      expect(SubscriptionsPulse::Processors::Stripe::Processor).to have_received(:new).with(api_key: "sk_test_fake")
    end

    it "calculates only the payment processors in the input" do
      allow(SubscriptionsPulse::Processors::Paypal::Processor).to receive(:new).and_return(processor)

      expect(described_class.calculate(stripe: { api_key: "sk_test_fake" }).keys).to eq([:stripe])
      expect(SubscriptionsPulse::Processors::Paypal::Processor).not_to have_received(:new)

      expect(described_class.calculate(paypal: { client_id: "id", client_secret: "secret" }).keys).to eq([:paypal])
      expect(SubscriptionsPulse::Processors::Stripe::Processor).to have_received(:new).once
    end

    it "requires at least one payment processor" do
      expect { described_class.calculate({}) }.to raise_error(SubscriptionsPulse::Error, /No payment processor/)
      expect { described_class.calculate(nil) }.to raise_error(SubscriptionsPulse::Error, /No payment processor/)
    end

    it "rejects unsupported payment processors" do
      expect { described_class.calculate(square: {}) }.to raise_error(SubscriptionsPulse::Error, /square/)
    end
  end
end
