# frozen_string_literal: true

# Builds real Stripe test-mode data for the live specs, one customer per metric, on test clocks so that
# subscriptions can start in the past and change during the current month. Deleting the clocks deletes
# their customers, subscriptions, and invoices. Subscriptions use inline prices (`price_data`) on a product
# created for the run: Stripe can't delete prices, but inline ones are hidden and don't stop the product
# from being deleted, so nothing is left behind.
class StripeFixtures
  DAY = 86_400
  PRICE_DATA = { currency: "usd", unit_amount: 1000, recurring: { interval: "month" } }.freeze
  CLOCK_TIMEOUT = 300
  POLL_INTERVAL = 3

  attr_reader :now, :customer_ids

  def initialize(api_key)
    @client = Stripe::StripeClient.new(api_key)
    @now = Time.now.utc
    @clocks = []
    @customer_ids = []
  end

  # Timeline (P = previous month start, M = current month start):
  # - P - 5 days: churned, expanded, contracted, and reactivated subscribe (reactivated cancels a day later).
  # - Middle of the previous month: previous_new subscribes.
  # - Between M and now: churned cancels, expanded and contracted change quantity, new and reactivated subscribe.
  # - Now: the clocks catch up with the real time.
  def create
    @product = request { @client.v1.products.create(name: "Subscriptions Pulse live spec") }
    clock_a = create_clock(previous_month_start - (5 * DAY))
    clock_b = create_clock(previous_month_start - (5 * DAY))

    churned, expanded, contracted = Array.new(3) { create_customer(clock_a) }
    reactivated, new_customer, previous_new = Array.new(3) { create_customer(clock_b) }

    churned_sub = subscribe(churned)
    expanded_sub = subscribe(expanded)
    contracted_sub = subscribe(contracted, quantity: 3)
    subscribe(reactivated, cancel_at: clock_a.frozen_time + DAY)

    advance_clocks((previous_month_start + ((current_month_start - previous_month_start) / 2)).to_i)
    subscribe(previous_new)

    advance_clocks((current_month_start + ((now - current_month_start) / 2)).to_i)
    request { @client.v1.subscriptions.cancel(churned_sub.id) }
    change_quantity(expanded_sub, 3, "create_prorations")
    change_quantity(contracted_sub, 1, "always_invoice")
    subscribe(reactivated)
    subscribe(new_customer)

    # Bill every renewal due until now, so the clocks match the time the statistics are calculated for.
    advance_clocks(now.to_i)
  end

  def delete
    @clocks.each { |clock| request { @client.v1.test_helpers.test_clocks.delete(clock.id) } }
  ensure
    request { @client.v1.products.delete(@product.id) } if @product
  end

  private

  def current_month_start
    Time.utc(now.year, now.month)
  end

  def previous_month_start
    now.month == 1 ? Time.utc(now.year - 1, 12) : Time.utc(now.year, now.month - 1)
  end

  def request(&)
    SubscriptionsPulse::Processors::Stripe.with_retries(&)
  end

  def create_clock(time)
    clock = request do
      @client.v1.test_helpers.test_clocks.create(frozen_time: time.to_i, name: "subscriptions_pulse live spec")
    end
    @clocks << clock
    clock
  end

  def create_customer(clock)
    customer = request do
      @client.v1.customers.create(
        test_clock: clock.id, payment_method: "pm_card_visa",
        invoice_settings: { default_payment_method: "pm_card_visa" }
      )
    end
    @customer_ids << customer.id
    customer
  end

  def subscribe(customer, quantity: 1, cancel_at: nil)
    request do
      @client.v1.subscriptions.create(
        {
          customer: customer.id, cancel_at: cancel_at,
          items: [{ price_data: PRICE_DATA.merge(product: @product.id), quantity: quantity }]
        }.compact
      )
    end
  end

  def change_quantity(subscription, quantity, proration_behavior)
    request do
      @client.v1.subscriptions.update(
        subscription.id,
        items: [{ id: subscription.items.data.first.id, quantity: quantity }], proration_behavior: proration_behavior
      )
    end
  end

  def advance_clocks(time)
    # Start every clock before waiting, so they advance in parallel.
    advancing = @clocks.map do |clock|
      request { @client.v1.test_helpers.test_clocks.advance(clock.id, frozen_time: time) }
    end
    advancing.each { |clock| wait_until_ready(clock) }
  end

  def wait_until_ready(clock)
    deadline = Time.now + CLOCK_TIMEOUT
    loop do
      status = request { @client.v1.test_helpers.test_clocks.retrieve(clock.id) }.status
      return if status == "ready"
      raise "Test clock #{clock.id} is #{status}" if status == "internal_failure" || Time.now > deadline

      sleep POLL_INTERVAL
    end
  end
end
