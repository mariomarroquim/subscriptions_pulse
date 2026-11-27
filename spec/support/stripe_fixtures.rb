# frozen_string_literal: true

# Creates real Stripe test-mode data for the live specs, billed now: a customer with a paid monthly subscription
# and a customer in a free trial. Subscriptions use inline prices (`price_data`) on a product created for the run.
# Deleting the customers cancels their subscriptions; Stripe can't delete prices, but inline ones are hidden and
# don't stop the product from being deleted.
class StripeFixtures
  PRICE_DATA = { currency: "usd", unit_amount: 1000, recurring: { interval: "month" } }.freeze

  def initialize(api_key)
    @client = Stripe::StripeClient.new(api_key)
    @customers = []
  end

  def create
    @product = request { @client.v1.products.create(name: "Subscriptions Pulse live spec") }
    subscribe(create_customer)
    subscribe(create_customer, trial_period_days: 7)
  end

  def delete
    @customers.each { |customer| request { @client.v1.customers.delete(customer.id) } }
  ensure
    request { @client.v1.products.delete(@product.id) } if @product
  end

  private

  def request(&)
    SubscriptionsPulse::Processors::Stripe.with_retries(&)
  end

  def create_customer
    customer = request do
      @client.v1.customers.create(
        payment_method: "pm_card_visa", invoice_settings: { default_payment_method: "pm_card_visa" }
      )
    end
    @customers << customer
    customer
  end

  def subscribe(customer, **)
    request do
      @client.v1.subscriptions.create(
        customer: customer.id, items: [{ price_data: PRICE_DATA.merge(product: @product.id) }], **
      )
    end
  end
end
