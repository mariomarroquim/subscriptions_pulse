# frozen_string_literal: true

require "stripe"

module SubscriptionsPulse
  module Processors
    # Everything specific to Stripe: turns a Stripe account into MRR Segments.
    #
    # MRR history is rebuilt from invoices, which Stripe keeps for good (events expire after 30 days):
    # - Each subscription invoice line adds its price's monthly amount to the customer during the line's period.
    # - Proration lines (invoiced or still pending) add or remove the prorated price, so upgrades and
    #   downgrades show up when they happen.
    # - Everything a subscription contributes stops when the subscription ends.
    module Stripe
      MAX_RETRIES = 5

      # Runs a Stripe request, retrying with exponential backoff when Stripe rate-limits it or the connection fails.
      def self.with_retries(max_retries: MAX_RETRIES)
        attempts = 0
        begin
          yield
        rescue ::Stripe::RateLimitError, ::Stripe::APIConnectionError
          attempts += 1
          raise if attempts > max_retries

          sleep((2**(attempts - 1)) + rand)
          retry
        end
      end

      # Fetches the account's prices, subscriptions, invoices, and pending invoice items.
      class Processor
        PAGE_SIZE = 100

        # api_key: secret or restricted (read-only) key.
        def initialize(api_key:)
          raise Error, "Missing Stripe API key" if api_key.to_s.empty?

          @client = ::Stripe::StripeClient.new(api_key)
        end

        def segments
          entries = invoice_entries.concat(pending_item_entries)
          converter = Segments.new(
            prices: prices(entries.map { it[2] }),
            subscriptions: list_all(@client.v1.subscriptions, status: "all")
          )

          entries.filter_map { converter.segment(*it) }
        end

        private

        # Recurring prices, plus the ones of the items missing from the list: inline prices (created with
        # `price_data`) are archived and hidden from it.
        def prices(items)
          listed = list_all(@client.v1.prices, type: "recurring")
          missing = items.filter_map { Segments.price_id(it) }.uniq - listed.map(&:id)
          listed + missing.map { |id| Stripe.with_retries { @client.v1.prices.retrieve(id) } }
        end

        # [customer, subscription, line, proration?] for subscription lines and proration lines of non-void invoices.
        def invoice_entries
          list_all(@client.v1.invoices, {}).reject { it.status == "void" }.flat_map do |invoice|
            invoice_lines(invoice).filter_map do |line|
              details = Segments.subscription_details(line)
              [invoice.customer, details.subscription, line, details.proration] if details
            end
          end
        end

        # [customer, subscription, item, true] for proration invoice items not yet invoiced.
        def pending_item_entries
          list_all(@client.v1.invoice_items, pending: true).filter_map do |item|
            subscription = item.parent&.subscription_details&.subscription
            [item.customer, subscription, item, true] if subscription && item.proration
          end
        end

        def invoice_lines(invoice)
          return invoice.lines.data unless invoice.lines.has_more

          list_all(@client.v1.invoices.line_items, {}, invoice.id)
        end

        def list_all(service, params, *)
          results = []
          starting_after = nil

          loop do
            page_params = params.merge(limit: PAGE_SIZE, starting_after: starting_after).compact
            page = Stripe.with_retries { service.list(*, page_params) }
            results.concat(page.data)
            break unless page.has_more && page.data.any?

            starting_after = page.data.last.id
          end

          results
        end
      end

      # Converts invoice lines and invoice items into Segments.
      class Segments
        # Months in one billing interval of each type, to normalize prices to a monthly amount.
        MONTHS_PER_INTERVAL = {
          "day" => Rational(12, 365), "week" => Rational(12, 52), "month" => 1r, "year" => 12r
        }.freeze

        # The subscription details of an invoice line that is a subscription charge or a subscription proration.
        def self.subscription_details(line)
          parent = line.parent
          return unless parent

          details = parent.subscription_item_details if parent.type == "subscription_item_details"
          details ||= proration_details(parent)
          details if details&.subscription
        end

        def self.proration_details(parent)
          parent.invoice_item_details if parent.type == "invoice_item_details" && parent.invoice_item_details&.proration
        end
        private_class_method :proration_details

        # The price of an invoice line or invoice item.
        def self.price_id(item)
          item.pricing&.price_details&.price
        end

        def initialize(prices:, subscriptions:)
          @prices = prices.to_h { [it.id, it] }
          @ended_at = subscriptions.to_h { [it.id, it.ended_at] }
        end

        # item: an invoice line or invoice item; a negative amount removes MRR (e.g. unused time after a change).
        def segment(customer, subscription, item, proration)
          price = recurring_price(item)
          return if price.nil? || item.amount.zero?

          amount = full_period_amount(item, proration, price)
          period = active_period(item, subscription)
          return unless amount && period

          mrr = monthly(amount, price.recurring) * (item.amount <=> 0)
          Segment.new(
            customer: customer, currency: item.currency, starts_at: period.first, ends_at: period.last, mrr: mrr
          )
        end

        private

        def recurring_price(item)
          price = @prices[self.class.price_id(item)]
          price if price&.recurring
        end

        # The amount of a whole billing interval; prorated lines of prices without a unit amount (tiered) are skipped.
        def full_period_amount(item, proration, price)
          return price.unit_amount_decimal.to_r * (item.quantity || 1) if price.unit_amount_decimal

          item.amount.abs.to_r unless proration
        end

        # The item's period, cut short when the subscription ended earlier.
        def active_period(item, subscription)
          starts_at = item.period.start
          ends_at = [item.period.end, @ended_at[subscription]].compact.min
          [starts_at, ends_at] if ends_at > starts_at
        end

        def monthly(amount, recurring)
          amount / (MONTHS_PER_INTERVAL.fetch(recurring.interval) * recurring.interval_count)
        end
      end
    end
  end
end
