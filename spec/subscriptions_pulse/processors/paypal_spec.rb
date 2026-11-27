# frozen_string_literal: true

# Mocks the PayPal client with fake API responses, so it runs offline.
RSpec.describe SubscriptionsPulse::Processors::Paypal do
  subject(:statistics) { SubscriptionsPulse.calculate(paypal: credentials)[:paypal] }

  let(:credentials) { { client_id: "fake_client_id", client_secret: "fake_client_secret" } }
  let(:controller) { instance_double(PaypalServerSdk::SubscriptionsController) }
  let(:client) { instance_double(PaypalServerSdk::Client, subscriptions: controller) }

  let(:plans) do
    {
      "P-MONTHLY" => plan("P-MONTHLY", [cycle(1, "MONTH", "10.00")]),
      "P-YEARLY" => plan("P-YEARLY", [cycle(1, "YEAR", "120.00")]),
      "P-TRIAL" => plan("P-TRIAL", [cycle(1, "WEEK", nil, total: 1, tenure: "TRIAL"), cycle(2, "MONTH", "20.00")]),
      "P-SETUP" => plan("P-SETUP", [cycle(1, "MONTH", "10.00")], setup_fee: "5.00")
    }
  end

  # Subscription => its payments.
  let(:records) do
    {
      # New: subscribed this month.
      subscription("I-NEW", "P-MONTHLY", at(11, 5)) => [payment("10.00", at(11, 5))],
      # New: a free trial week, then the first payment.
      subscription("I-TRIAL", "P-TRIAL", at(11, 1)) => [payment("20.00", at(11, 8))],
      # New: the first payment includes the setup fee, which isn't MRR.
      subscription("I-SETUP", "P-SETUP", at(11, 6)) => [payment("15.00", at(11, 6))],
      # Expanded: the quantity went from 1 to 3 at the renewal.
      subscription("I-EXPANDED", "P-MONTHLY", at(9, 10)) => [
        payment("10.00", at(9, 10)), payment("10.00", at(10, 10)), payment("30.00", at(11, 10, hour: 3))
      ],
      # Contracted: the quantity went from 3 to 1 at the renewal; taxes aren't MRR.
      subscription("I-CONTRACTED", "P-MONTHLY", at(9, 12)) => [
        payment("30.00", at(9, 12)), payment("30.00", at(10, 12)), payment("11.00", at(11, 12), tax: "1.00")
      ],
      # Churned: cancelled before the end of the paid cycle.
      subscription("I-CHURNED", "P-MONTHLY", at(9, 25), status: "CANCELLED", updated_at: at(11, 12)) => [
        payment("10.00", at(9, 25)), payment("10.00", at(10, 25))
      ],
      # Reactivated: paid in July, suspended, and billed again this month.
      subscription("I-REACTIVATED", "P-MONTHLY", at(7, 1)) => [payment("10.00", at(7, 1)), payment("10.00", at(11, 3))],
      # New in the previous month, yearly.
      subscription("I-PREVIOUS-NEW", "P-YEARLY", at(10, 15)) => [payment("120.00", at(10, 15))],
      # Ignored: declined payments weren't billed.
      subscription("I-DECLINED", "P-MONTHLY", at(11, 2)) => [payment("10.00", at(11, 2), status: "DECLINED")],
      # Ignored: still in the free trial.
      subscription("I-TRIALING", "P-TRIAL", at(11, 15)) => []
    }
  end

  before do
    allow(Time).to receive(:now).and_return(Time.utc(2026, 11, 20))
    allow(PaypalServerSdk::Client).to receive(:new).and_return(client)
    allow(controller).to receive(:list_subscriptions) do |options|
      first = (options["page"] - 1) * options["page_size"]
      response(PaypalServerSdk::SubscriptionCollection.from_hash(
                 "subscriptions" => records.keys[first, options["page_size"]] || []
               ))
    end
    allow(controller).to receive(:get_billing_plan) { |id| response(PaypalServerSdk::BillingPlan.from_hash(plans.fetch(id))) }
    allow(controller).to receive(:list_subscription_transactions) do |options|
      response(transactions_list(payments_of(options["id"]), options["start_time"], options["end_time"]))
    end
  end

  def at(month, day, year = 2026, hour: 0)
    Time.utc(year, month, day, hour).iso8601
  end

  def response(data)
    instance_double(PaypalServerSdk::ApiResponse, data: data)
  end

  def money(value, currency = "USD")
    value && { "currency_code" => currency, "value" => value }
  end

  def cycle(sequence, unit, price, total: 0, tenure: "REGULAR", count: 1, currency: "USD")
    {
      "sequence" => sequence, "tenure_type" => tenure, "total_cycles" => total,
      "frequency" => { "interval_unit" => unit, "interval_count" => count },
      "pricing_scheme" => price && { "fixed_price" => money(price, currency) }
    }.compact
  end

  def plan(id, cycles, setup_fee: nil)
    {
      "id" => id, "status" => "ACTIVE", "billing_cycles" => cycles,
      "payment_preferences" => { "setup_fee" => money(setup_fee) }.compact
    }
  end

  def subscription(id, plan_id, started_at, status: "ACTIVE", updated_at: started_at, payer: "PAYER-#{id}")
    {
      "id" => id, "plan_id" => plan_id, "status" => status, "start_time" => started_at, "create_time" => started_at,
      "status_update_time" => updated_at, "subscriber" => { "payer_id" => payer }.compact
    }
  end

  def payment(gross, time, status: "COMPLETED", tax: nil, shipping: nil, currency: "USD")
    @next_id = (@next_id || 0) + 1
    {
      "id" => "TX-#{@next_id}", "status" => status, "time" => time,
      "amount_with_breakdown" => {
        "gross_amount" => money(gross, currency), "tax_amount" => money(tax, currency),
        "shipping_amount" => money(shipping, currency), "fee_amount" => money("0.50", currency),
        "net_amount" => money(gross, currency)
      }.compact
    }
  end

  def no_movements
    { new: 0, expanded: 0, reactivated: 0, churned: 0, contracted: 0 }
  end

  def payments_of(id)
    records.find { |subscription, _| subscription["id"] == id }&.last || []
  end

  def transactions_list(payments, from, to, total_pages: 1)
    in_range = payments.select { Time.iso8601(it["time"]).between?(Time.iso8601(from), Time.iso8601(to)) }
    PaypalServerSdk::TransactionsList.from_hash("transactions" => in_range, "total_pages" => total_pages)
  end

  it "calculates the current month statistics" do
    expect(statistics[:current_month]).to eq(
      revenue: { usd: { new: 4000, expanded: 2000, reactivated: 1000, churned: 1000, contracted: 2000 } },
      customers: { new: 3, expanded: 1, reactivated: 1, churned: 1, contracted: 1 }
    )
  end

  it "calculates the previous month statistics" do
    expect(statistics[:previous_month]).to eq(
      revenue: { usd: { new: 1000, expanded: 0, reactivated: 0, churned: 0, contracted: 0 } },
      customers: { new: 1, expanded: 0, reactivated: 0, churned: 0, contracted: 0 }
    )
  end

  it "lists subscriptions of every status PayPal lists and asks for each plan once" do
    statistics

    expect(controller).to have_received(:list_subscriptions)
      .with("statuses" => "ACTIVE,SUSPENDED,CANCELLED,EXPIRED", "page_size" => 20, "page" => 1)
    expect(controller).to have_received(:get_billing_plan).exactly(plans.size).times
  end

  it "asks for payments since the day before each subscription was created" do
    statistics

    expect(controller).to have_received(:list_subscription_transactions)
      .with("id" => "I-NEW", "start_time" => at(11, 4), "end_time" => Time.utc(2026, 11, 20).iso8601)
  end

  it "ignores subscriptions waiting for approval, which were never billed" do
    records[subscription("I-PENDING", "P-MONTHLY", at(11, 5), status: "APPROVAL_PENDING")] = []

    expect(statistics[:current_month][:customers][:new]).to eq(3)
    expect(controller).not_to have_received(:list_subscription_transactions).with(hash_including("id" => "I-PENDING"))
  end

  it "counts the subscriptions of a payer as one customer" do
    allow(controller).to receive(:list_subscriptions).and_return(
      response(PaypalServerSdk::SubscriptionCollection.from_hash(
                 "subscriptions" => [subscription("I-NEW", "P-MONTHLY", at(11, 5), payer: "PAYER-1"),
                                     subscription("I-SETUP", "P-SETUP", at(11, 6), payer: "PAYER-1")]
               ))
    )

    expect(statistics[:current_month]).to include(
      revenue: { usd: { new: 2000, expanded: 0, reactivated: 0, churned: 0, contracted: 0 } },
      customers: hash_including(new: 1)
    )
  end

  it "counts each customer in one metric only, comparing all of its subscriptions together" do
    records.replace(
      # Moved to a bigger subscription: expanded, not churned and new.
      subscription("I-OLD", "P-MONTHLY", at(10, 20), status: "CANCELLED", updated_at: at(11, 10), payer: "MOVED") =>
        [payment("10.00", at(10, 20))],
      subscription("I-BIGGER", "P-MONTHLY", at(11, 10), payer: "MOVED") => [payment("20.00", at(11, 10))],
      # Replaced a subscription by an equal one: no movement.
      subscription("I-SAME-OLD", "P-MONTHLY", at(10, 20), status: "CANCELLED", updated_at: at(11, 10), payer: "SAME") =>
        [payment("10.00", at(10, 20))],
      subscription("I-SAME-NEW", "P-MONTHLY", at(11, 10), payer: "SAME") => [payment("10.00", at(11, 10))],
      # Two subscriptions started this month: one new customer.
      subscription("I-TWO-A", "P-MONTHLY", at(11, 5), payer: "TWO") => [payment("10.00", at(11, 5))],
      subscription("I-TWO-B", "P-YEARLY", at(11, 5), payer: "TWO") => [payment("120.00", at(11, 5))]
    )

    expect(statistics[:current_month]).to eq(
      revenue: { usd: no_movements.merge(new: 2000, expanded: 1000) },
      customers: no_movements.merge(new: 1, expanded: 1)
    )
  end

  it "counts every payment that wasn't declined, even if it was refunded later" do
    records.replace(
      %w[COMPLETED PENDING REFUNDED PARTIALLY_REFUNDED DECLINED].to_h do |status|
        [subscription("I-#{status}", "P-MONTHLY", at(11, 5)), [payment("10.00", at(11, 5), status: status)]]
      end
    )

    expect(statistics[:current_month]).to eq(
      revenue: { usd: no_movements.merge(new: 4000) }, customers: no_movements.merge(new: 4)
    )
  end

  it "leaves taxes and shipping out of the amount" do
    records.replace(
      subscription("I-SHIPPED", "P-MONTHLY", at(11, 5)) => [payment("13.50", at(11, 5), tax: "1.00", shipping: "2.50")]
    )

    expect(statistics[:current_month][:revenue][:usd][:new]).to eq(1000)
  end

  it "counts a payment of just the setup fee as no revenue, and the next one as the first cycle" do
    records.replace(
      subscription("I-SETUP", "P-SETUP",
                   at(11, 6)) => [payment("5.00", at(11, 6)), payment("10.00", at(11, 6, hour: 1))]
    )

    expect(statistics[:current_month][:revenue][:usd][:new]).to eq(1000)
  end

  it "counts billing cycles priced by tiers" do
    plans["P-TIERED"] = plan("P-TIERED", [cycle(1, "MONTH", nil)]).tap do |tiered|
      tiered["billing_cycles"][0]["pricing_scheme"] = {
        "pricing_model" => "TIERED",
        "tiers" => [{ "starting_quantity" => "1", "amount" => money("10.00") }]
      }
    end
    records.replace(subscription("I-TIERED", "P-TIERED", at(11, 5)) => [payment("25.00", at(11, 5))])

    expect(statistics[:current_month][:revenue][:usd][:new]).to eq(2500)
  end

  it "identifies subscribers without a payer ID by email, or else by subscription" do
    by_email = subscription("I-NEW", "P-MONTHLY", at(11, 5), payer: nil)
    by_email["subscriber"]["email_address"] = "buyer@example.com"
    records.replace(
      by_email => [payment("10.00", at(11, 5))],
      subscription("I-SETUP", "P-SETUP", at(11, 6), payer: nil).merge("subscriber" => nil) =>
        [payment("15.00", at(11, 6))]
    )

    expect(statistics[:current_month][:customers][:new]).to eq(2)
  end

  it "normalizes billing intervals to monthly amounts" do
    plans["P-WEEKLY"] = plan("P-WEEKLY", [cycle(1, "WEEK", "12.00", count: 2)])
    plans["P-DAILY"] = plan("P-DAILY", [cycle(1, "DAY", "1.00")])
    plans["P-QUARTERLY"] = plan("P-QUARTERLY", [cycle(1, "MONTH", "30.00", count: 3)])
    records.replace(
      subscription("I-WEEKLY", "P-WEEKLY", at(11, 10)) => [payment("12.00", at(11, 10))],
      subscription("I-QUARTERLY", "P-QUARTERLY", at(9, 5)) => [payment("30.00", at(9, 5))],
      subscription("I-DAILY", "P-DAILY", at(11, 19, hour: 12)) => [payment("1.00", at(11, 19, hour: 12))],
      subscription("I-YEARLY", "P-YEARLY", at(11, 5)) => [payment("120.00", at(11, 5))]
    )

    # Weekly: 1200 * 52 / 12 / 2 = 2600; daily: 100 * 365 / 12 = 3041.67; yearly: 12000 / 12 = 1000.
    # Quarterly: 3000 / 3 = 1000, paid in September and still running, so it's no movement.
    expect(statistics[:current_month][:revenue][:usd][:new]).to eq(6642)
    expect(statistics[:previous_month][:customers][:new]).to eq(0)
  end

  it "rounds monthly revenue to whole units of the currency" do
    records.replace(subscription("I-YEARLY", "P-YEARLY", at(11, 5)) => [payment("10.00", at(11, 5))])

    expect(statistics[:current_month][:revenue][:usd][:new]).to eq(83)
  end

  it "keeps paying monthly subscriptions active until the next renewal, at the end of short months" do
    allow(Time).to receive(:now).and_return(Time.utc(2027, 3, 1, 12))
    records.replace(
      subscription("I-JAN31", "P-MONTHLY", at(1, 31, 2027)) => [payment("10.00", at(1, 31, 2027)),
                                                                payment("10.00", at(2, 28, 2027))]
    )

    expect(statistics[:current_month][:customers]).to eq(new: 0, expanded: 0, reactivated: 0, churned: 0, contracted: 0)
    expect(statistics[:previous_month][:customers][:new]).to eq(0)
  end

  it "stops at the end of a plan's last billing cycle" do
    plans["P-TWO-MONTHS"] = plan("P-TWO-MONTHS", [cycle(1, "MONTH", "10.00", total: 2)])
    records.replace(
      subscription("I-EXPIRED", "P-TWO-MONTHS", at(9, 1), status: "EXPIRED", updated_at: at(11, 1)) => [
        payment("10.00", at(9, 1)), payment("10.00", at(10, 1)), payment("10.00", at(11, 1))
      ]
    )

    expect(statistics[:previous_month][:revenue][:usd]).to include(churned: 1000)
    expect(statistics[:current_month][:customers]).to eq(new: 0, expanded: 0, reactivated: 0, churned: 0, contracted: 0)
  end

  it "churns suspended subscriptions when they're suspended" do
    records.replace(
      subscription("I-SUSPENDED", "P-MONTHLY", at(10, 25), status: "SUSPENDED", updated_at: at(11, 10)) => [
        payment("10.00", at(10, 25))
      ]
    )

    expect(statistics[:current_month][:revenue][:usd]).to include(churned: 1000)
  end

  it "groups revenue by currency, in each currency's smallest unit" do
    plans["P-EUR"] = plan("P-EUR", [cycle(1, "MONTH", "10.00", currency: "EUR")])
    plans["P-JPY"] = plan("P-JPY", [cycle(1, "MONTH", "1000", currency: "JPY")])
    plans["P-HUF"] = plan("P-HUF", [cycle(1, "MONTH", "1000", currency: "HUF")])
    records.replace(
      subscription("I-EUR", "P-EUR", at(11, 5)) => [payment("10.00", at(11, 5), currency: "EUR")],
      subscription("I-JPY", "P-JPY", at(11, 5)) => [payment("1000", at(11, 5), currency: "JPY")],
      subscription("I-HUF", "P-HUF", at(11, 5)) => [payment("1000", at(11, 5), currency: "HUF")],
      subscription("I-USD", "P-MONTHLY", at(11, 5)) => [payment("10.00", at(11, 5))]
    )

    expect(statistics[:current_month]).to eq(
      revenue: {
        eur: { new: 1000, expanded: 0, reactivated: 0, churned: 0, contracted: 0 },
        huf: { new: 100_000, expanded: 0, reactivated: 0, churned: 0, contracted: 0 },
        jpy: { new: 1000, expanded: 0, reactivated: 0, churned: 0, contracted: 0 },
        usd: { new: 1000, expanded: 0, reactivated: 0, churned: 0, contracted: 0 }
      },
      customers: { new: 4, expanded: 0, reactivated: 0, churned: 0, contracted: 0 }
    )
  end

  it "has no revenue entries without billed subscriptions" do
    records.replace(subscription("I-TRIALING", "P-TRIAL", at(11, 15)) => [])

    expect(statistics[:current_month]).to eq(
      revenue: {}, customers: { new: 0, expanded: 0, reactivated: 0, churned: 0, contracted: 0 }
    )
  end

  it "follows pagination of subscriptions" do
    records.replace(
      (1..21).to_h { |n| [subscription("I-#{n}", "P-MONTHLY", at(11, 5)), [payment("10.00", at(11, 5))]] }
    )

    expect(statistics[:current_month][:customers][:new]).to eq(21)
    expect(controller).to have_received(:list_subscriptions).twice
  end

  it "splits the range of payments while it has more than one page" do
    # Pretend a page holds one payment, and that ranges of up to 40 days fit in one page.
    allow(controller).to receive(:list_subscription_transactions) do |options|
      from, to = options.values_at("start_time", "end_time").map { Time.iso8601(it) }
      list = transactions_list(payments_of(options["id"]), options["start_time"], options["end_time"])
      if to - from > 40 * 86_400 && list.transactions.size > 1
        list.total_pages = list.transactions.size
        list.transactions = list.transactions.first(1)
      end
      response(list)
    end

    expect(statistics[:current_month]).to eq(
      revenue: { usd: { new: 4000, expanded: 2000, reactivated: 1000, churned: 1000, contracted: 2000 } },
      customers: { new: 3, expanded: 1, reactivated: 1, churned: 1, contracted: 1 }
    )
    expect(controller).to have_received(:list_subscription_transactions).with(hash_including("id" => "I-EXPANDED"))
                                                                        .at_least(3).times
  end

  it "retries rate-limited and failed requests" do
    attempts = 0
    allow(described_class).to receive(:sleep)
    allow(controller).to receive(:get_billing_plan) do |id|
      attempts += 1
      raise api_error(429) if attempts == 1
      raise Faraday::ConnectionFailed, "Connection reset" if attempts == 2
      raise api_error(503) if attempts == 3

      response(PaypalServerSdk::BillingPlan.from_hash(plans.fetch(id)))
    end

    expect(statistics[:current_month][:customers][:new]).to eq(3)
    expect(described_class).to have_received(:sleep).exactly(3).times
  end

  it "gives up after too many rate-limited requests" do
    allow(described_class).to receive(:sleep)
    allow(controller).to receive(:get_billing_plan).and_raise(api_error(429))

    expect { statistics }.to raise_error(PaypalServerSdk::SubscriptionErrorException)
    expect(controller).to have_received(:get_billing_plan).exactly(described_class::MAX_RETRIES + 1).times
  end

  it "doesn't retry other errors" do
    allow(described_class).to receive(:sleep)
    allow(controller).to receive(:get_billing_plan).and_raise(api_error(403))

    expect { statistics }.to raise_error(PaypalServerSdk::SubscriptionErrorException)
    expect(controller).to have_received(:get_billing_plan).once
  end

  def api_error(status)
    http_response = instance_double(PaypalServerSdk::HttpResponse, status_code: status, raw_body: "{}")
    PaypalServerSdk::SubscriptionErrorException.new("HTTP #{status}", http_response)
  end

  it "uses the given credentials in the live environment by default" do
    statistics

    expect(PaypalServerSdk::Client).to have_received(:new) do |client_credentials_auth_credentials:, environment:|
      expect(client_credentials_auth_credentials).to have_attributes(
        o_auth_client_id: "fake_client_id", o_auth_client_secret: "fake_client_secret"
      )
      expect(environment).to eq(PaypalServerSdk::Environment::PRODUCTION)
    end
  end

  it "uses the sandbox environment when asked to" do
    SubscriptionsPulse.calculate(paypal: credentials.merge(sandbox: true))

    expect(PaypalServerSdk::Client).to have_received(:new)
      .with(hash_including(environment: PaypalServerSdk::Environment::SANDBOX))
  end

  it "requires a client ID and secret" do
    expect { described_class::Processor.new(client_id: "", client_secret: "secret") }
      .to raise_error(SubscriptionsPulse::Error, /client ID or secret/)
    expect { described_class::Processor.new(client_id: "id", client_secret: nil) }
      .to raise_error(SubscriptionsPulse::Error, /client ID or secret/)
    expect { described_class::Processor.new(client_id: "id") }.to raise_error(ArgumentError, /client_secret/)
  end
end
