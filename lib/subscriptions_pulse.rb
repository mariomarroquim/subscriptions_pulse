# frozen_string_literal: true

require_relative "subscriptions_pulse/version"
require_relative "subscriptions_pulse/segment"
require_relative "subscriptions_pulse/movements"
require_relative "subscriptions_pulse/processors/stripe"
require_relative "subscriptions_pulse/processors/paypal"

# Monthly statistics (new, expanded, reactivated, churned, and contracted revenue and customers) for
# subscriptions of payment processors.
module SubscriptionsPulse
  class Error < StandardError; end
  # Your code goes here...

  # Each payment processor turns its options (e.g. API keys) into Segments: `Class.new(**options).segments`.
  PROCESSORS = { stripe: Processors::Stripe::Processor, paypal: Processors::Paypal::Processor }.freeze

  # Calculates the monthly statistics of each payment processor in the input, e.g.
  # SubscriptionsPulse.calculate(
  #   stripe: { api_key: "sk_..." },
  #   paypal: { client_id: "...", client_secret: "...", sandbox: false }
  # ). Only the payment processors in the input are calculated, and at least one is required.
  def self.calculate(processors)
    raise Error, "No payment processor given" if processors.nil? || processors.empty?

    now = Time.now.utc

    processors.to_h do |name, options|
      processor = PROCESSORS.fetch(name) { raise Error, "Unsupported payment processor: #{name}" }
      [name, Movements.new(processor.new(**options).segments).by_month(now)]
    end
  end
end
