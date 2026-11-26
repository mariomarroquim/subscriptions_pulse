# frozen_string_literal: true

module SubscriptionsPulse
  # A piece of a customer's monthly recurring revenue (MRR): what payment processors produce and Movements reads.
  #
  # - customer: the customer's ID in the payment processor.
  # - currency: ISO currency code, e.g. "usd" (any case).
  # - starts_at, ends_at: Unix timestamps of the half-open interval [starts_at, ends_at) when the MRR applies.
  # - mrr: Rational amount per month in the currency's smallest unit (e.g. cents); negative to remove MRR.
  Segment = Data.define(:customer, :currency, :starts_at, :ends_at, :mrr)
end
