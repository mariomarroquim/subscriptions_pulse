# frozen_string_literal: true

require "base64" # Needed by paypal-server-sdk, but no longer a default gem since Ruby 3.4.
require "date"
require "time"
require "paypal_server_sdk"

module SubscriptionsPulse
  module Processors
    # Everything specific to PayPal: turns a PayPal account into MRR Segments.
    #
    # MRR history is rebuilt from each subscription's payments (only what was billed counts):
    # - Each payment that wasn't declined adds its amount, without taxes, shipping, or the setup fee, to the
    #   subscriber during the billing cycle it paid for, following the plan's billing cycles (free trials included).
    # - Changes (quantity or plan) apply from the next billing cycle on, as PayPal bills them.
    # - Everything a subscription contributes stops when it's cancelled, suspended, or expired.
    module Paypal
      MAX_RETRIES = 5

      # Runs a PayPal request, retrying with exponential backoff when PayPal rate-limits it, fails on its side
      # (5xx), or the connection fails.
      def self.with_retries
        attempts = 0
        begin
          yield
        rescue PaypalServerSdk::APIException, Faraday::ConnectionFailed, Faraday::TimeoutError => e
          attempts += 1
          raise if attempts > MAX_RETRIES || !retryable?(e)

          sleep((2**(attempts - 1)) + rand)
          retry
        end
      end

      def self.retryable?(error)
        return true unless error.is_a?(PaypalServerSdk::APIException)

        error.response_code == 429 || error.response_code.to_i >= 500
      end
      private_class_method :retryable?

      # Fetches the account's subscriptions, their plans, and their payments.
      class Processor
        PAGE_SIZE = 20 # The most PayPal accepts for subscriptions.
        # Every status the subscription list accepts. Subscriptions waiting for the buyer's approval are never
        # listed, and never billed.
        LISTED_STATUSES = "ACTIVE,SUSPENDED,CANCELLED,EXPIRED"
        UNBILLED_STATUSES = %w[APPROVAL_PENDING APPROVED].freeze
        DAY = 86_400

        # client_id, client_secret: credentials of a REST app; sandbox: true for sandbox credentials.
        def initialize(client_id:, client_secret:, sandbox: false)
          raise Error, "Missing PayPal client ID or secret" if client_id.to_s.empty? || client_secret.to_s.empty?

          @client = PaypalServerSdk::Client.new(
            client_credentials_auth_credentials: PaypalServerSdk::ClientCredentialsAuthCredentials.new(
              o_auth_client_id: client_id, o_auth_client_secret: client_secret
            ),
            environment: sandbox ? PaypalServerSdk::Environment::SANDBOX : PaypalServerSdk::Environment::PRODUCTION
          )
        end

        def segments
          now = Time.now.utc
          subscriptions = list_subscriptions
          plans = subscriptions.map(&:plan_id).uniq.to_h { [it, plan(it)] }

          subscriptions.flat_map do |subscription|
            next [] if UNBILLED_STATUSES.include?(subscription.status)

            Segments.new(subscription, plans.fetch(subscription.plan_id)).build(payments(subscription, now))
          end
        end

        private

        def list_subscriptions
          (1..).each_with_object([]) do |page, results|
            batch = request do
              @client.subscriptions.list_subscriptions(
                "statuses" => LISTED_STATUSES, "page_size" => PAGE_SIZE, "page" => page
              )
            end.subscriptions || []
            results.concat(batch)
            break results if batch.size < PAGE_SIZE
          end
        end

        def plan(id)
          request { @client.subscriptions.get_billing_plan(id) }
        end

        # Every payment of the subscription, from a day before it was created until now.
        def payments(subscription, now)
          created_at = Time.iso8601(subscription.create_time || subscription.start_time)
          transactions(subscription.id, created_at - DAY, now).uniq(&:id)
        end

        # Transactions can't be paged, so a range with more than one page is split in two.
        def transactions(id, from, to)
          list = transactions_page(id, from, to)
          return list.transactions || [] if (list.total_pages || 1) <= 1 || to - from < 2

          middle = from + ((to - from) / 2).floor
          transactions(id, from, middle) + transactions(id, middle, to)
        end

        def transactions_page(id, from, to)
          request do
            @client.subscriptions.list_subscription_transactions(
              "id" => id, "start_time" => from.utc.iso8601, "end_time" => to.utc.iso8601
            )
          end
        end

        def request(&) = Paypal.with_retries(&).data
      end

      # Converts a subscription's payments into Segments, one per billing cycle paid for.
      class Segments
        # Months in one billing interval of each unit, to normalize amounts to a month.
        MONTHS_PER_INTERVAL = {
          "DAY" => Rational(12, 365), "WEEK" => Rational(12, 52), "MONTH" => 1r, "YEAR" => 12r
        }.freeze
        # Currencies without a smallest unit below the main one, like Stripe's; all others are in hundredths.
        # PayPal formats HUF and TWD without decimals, but Stripe counts them in hundredths, so they are here too.
        ZERO_DECIMAL_CURRENCIES = %w[JPY].freeze
        # Statuses that stop a subscription's MRR at its last status change.
        ENDED_STATUSES = %w[CANCELLED SUSPENDED EXPIRED].freeze

        def self.time(iso8601) = Time.iso8601(iso8601).to_i

        def initialize(subscription, plan)
          @customer = customer_id(subscription)
          @ended_at = Segments.time(subscription.status_update_time) if ENDED_STATUSES.include?(subscription.status)
          @schedule = Schedule.new(plan, Segments.time(subscription.start_time || subscription.create_time))
          @setup_fee = plan.payment_preferences&.setup_fee
        end

        # Payments are matched with the plan's paid billing cycles in order, starting when the subscription started.
        def build(transactions)
          segments = billed(transactions).each_with_object([]) do |payment, result|
            amount = recurring_amount(payment)
            next unless amount.positive?

            period = @schedule.next_period(Segments.time(payment.time))
            break result unless period # Every cycle of the plan was paid for already.

            result << segment(payment, amount, *period)
          end
          segments.compact
        end

        private

        # The payer's PayPal account, or else their email, or else the subscription (e.g. paid with a card).
        def customer_id(subscription)
          subscriber = subscription.subscriber
          subscriber&.payer_id || subscriber&.email_address || subscription.id
        end

        def billed(transactions)
          transactions.reject { it.status == "DECLINED" }.sort_by { Segments.time(it.time) }
        end

        # The amount paid for the subscription itself: without taxes and shipping, and without the setup fee, which
        # comes with the first payment (or alone, leaving nothing).
        def recurring_amount(payment)
          breakdown = payment.amount_with_breakdown
          amount = minor_units(breakdown.gross_amount) - minor_units(breakdown.tax_amount) -
                   minor_units(breakdown.shipping_amount)
          setup_fee = @setup_fee
          @setup_fee = nil
          setup_fee&.currency_code&.downcase == currency(payment) ? amount - minor_units(setup_fee) : amount
        end

        def segment(payment, amount, starts_at, ends_at, frequency)
          ends_at = [ends_at, @ended_at].compact.min
          months = MONTHS_PER_INTERVAL[frequency.interval_unit]
          return unless months && ends_at > starts_at

          Segment.new(
            customer: @customer, currency: currency(payment), starts_at: starts_at, ends_at: ends_at,
            mrr: amount / (months * Schedule.count(frequency))
          )
        end

        def currency(payment)
          payment.amount_with_breakdown.gross_amount.currency_code.downcase
        end

        def minor_units(money)
          return 0r unless money

          money.value.to_r * (ZERO_DECIMAL_CURRENCIES.include?(money.currency_code.upcase) ? 1 : 100)
        end
      end

      # Walks a plan's billing cycles from when a subscription started, to tell which period each payment paid for.
      class Schedule
        def self.count(frequency) = frequency.interval_count.to_i.clamp(1..)

        DAY = 86_400

        # The time one billing interval after `from`; months and years follow the calendar.
        def self.advance(from, frequency)
          count = count(frequency)
          case frequency.interval_unit
          when "DAY" then from + (count * DAY)
          when "WEEK" then from + (count * 7 * DAY)
          when "YEAR" then add_months(from, 12 * count)
          else add_months(from, count)
          end
        end

        # Date#>> keeps the day of the month, or uses the month's last day when it's shorter.
        def self.add_months(from, months)
          date = Time.at(from).utc.to_date
          from + (((date >> months) - date).to_i * DAY)
        end

        def initialize(plan, starts_at)
          @cycles = cycles(plan.billing_cycles.sort_by(&:sequence))
          @cursor = starts_at
        end

        # [starts_at, ends_at, frequency] of the next cycle with a price, after skipping free cycles (trials); nil
        # after the plan's last cycle. When billing resumed later than scheduled (e.g. reactivated after a
        # suspension), the cycle starts with the payment instead.
        def next_period(paid_at)
          while (cycle = following)
            frequency = cycle.frequency
            return period(paid_at, frequency) unless free?(cycle)

            @cursor = Schedule.advance(@cursor, frequency)
          end
        end

        private

        def period(paid_at, frequency)
          @cursor = paid_at if paid_at >= Schedule.advance(@cursor, frequency)
          starts_at = @cursor
          @cursor = Schedule.advance(starts_at, frequency)
          [starts_at, @cursor, frequency]
        end

        # Each cycle repeated as many times as it runs (regular cycles without a limit repeat forever).
        def cycles(billing_cycles)
          Enumerator.new do |yielder|
            billing_cycles.each do |cycle|
              if cycle.total_cycles.to_i.zero?
                loop { yielder << cycle }
              else
                cycle.total_cycles.times { yielder << cycle }
              end
            end
          end
        end

        # Kernel#loop would swallow the end of the cycles, so this returns nil instead.
        def following
          @cycles.next
        rescue StopIteration
          nil
        end

        # Free trials have no pricing scheme or a zero fixed price; tiered and volume prices have tiers instead.
        def free?(cycle)
          scheme = cycle.pricing_scheme
          return true unless scheme
          return scheme.fixed_price.value.to_r.zero? if scheme.fixed_price

          Array(scheme.tiers).empty?
        end
      end
    end
  end
end
