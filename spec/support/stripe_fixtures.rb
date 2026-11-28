# frozen_string_literal: true

require "securerandom"

# Creates real Stripe test-mode data for the live specs, billed now: a customer with a paid monthly subscription
# and a customer in a free trial. Subscriptions use inline prices (`price_data`) on a product created for the run.
# Deleting the customers cancels their subscriptions; Stripe can't delete prices, but inline ones are hidden and
# don't stop the product from being deleted. Finalized invoices can't be deleted either, and stay in the account.
#
# Everything is cleaned up even when the specs fail:
# - Creations use idempotency keys, so a retried request can't create an untracked duplicate.
# - `delete` tries every object, even after an error, and raises the first error at the end.
#   The live specs call it in `after(:all)`, which RSpec runs even when `before(:all)` fails.
# - Every object is tagged with METADATA, and `create` first deletes tagged leftovers older than STALE_AFTER,
#   from runs that were killed before cleaning up (newer ones may belong to a concurrent run).
class StripeFixtures
  PRICE_DATA = { currency: "usd", unit_amount: 1000, recurring: { interval: "month" } }.freeze
  METADATA = { subscriptions_pulse_live_spec: "true" }.freeze
  STALE_AFTER = 3600

  def initialize(api_key)
    @client = Stripe::StripeClient.new(api_key)
    @customers = []
  end

  def customer_ids
    @customers.map(&:id)
  end

  def create
    delete_leftovers
    @product = request do |opts|
      @client.v1.products.create({ name: "Subscriptions Pulse live spec", metadata: METADATA }, opts)
    end
    subscribe(create_customer)
    subscribe(create_customer, trial_period_days: 7)
  end

  def delete
    errors = delete_all(@customers.map(&:id), @client.v1.customers) +
             delete_all([@product&.id].compact, @client.v1.products)
    raise errors.first if errors.any?
  end

  private

  def request
    opts = { idempotency_key: SecureRandom.uuid }
    SubscriptionsPulse::Processors::Stripe.with_retries { yield opts }
  end

  def create_customer
    params = {
      payment_method: "pm_card_visa", invoice_settings: { default_payment_method: "pm_card_visa" }, metadata: METADATA
    }
    customer = request { |opts| @client.v1.customers.create(params, opts) }
    @customers << customer
    customer
  end

  def subscribe(customer, **options)
    params = {
      customer: customer.id, items: [{ price_data: PRICE_DATA.merge(product: @product.id) }], metadata: METADATA,
      **options
    }
    request { |opts| @client.v1.subscriptions.create(params, opts) }
  end

  # Customers first, then products. Failures only warn: they're retried by the next run.
  def delete_leftovers
    created = { lt: Time.now.to_i - STALE_AFTER }
    errors = [@client.v1.customers, @client.v1.products].flat_map do |service|
      delete_all(tagged(service, created: created), service)
    rescue StandardError => e
      [e]
    end
    errors.each { warn "Couldn't delete leftover Stripe live spec data: #{it.message}" }
  end

  def tagged(service, params)
    list = request { service.list(params.merge(limit: 100)) }
    list.auto_paging_each.select { it.metadata.to_h.transform_keys(&:to_sym) >= METADATA }.map(&:id)
  end

  # Deletes every ID, even after errors, and returns the errors. Missing objects were already deleted
  # (e.g. by a concurrent run's cleanup).
  def delete_all(ids, service)
    ids.filter_map do |id|
      request { service.delete(id) }
      nil
    rescue Stripe::InvalidRequestError => e
      e unless e.code == "resource_missing"
    rescue StandardError => e
      e
    end
  end
end
