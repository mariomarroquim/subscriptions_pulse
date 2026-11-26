# frozen_string_literal: true

# Mocks the Stripe client with fake API responses, so it runs offline.
RSpec.describe SubscriptionsPulse::Processors::Stripe do
  subject(:statistics) { SubscriptionsPulse.calculate(stripe: { api_key: api_key })[:stripe] }

  let(:api_key) { "sk_test_fake" }

  let(:prices) { instance_double(Stripe::PriceService) }
  let(:subscriptions) { instance_double(Stripe::SubscriptionService) }
  let(:invoices) { instance_double(Stripe::InvoiceService, line_items: line_items) }
  let(:line_items) { instance_double(Stripe::InvoiceLineItemService) }
  let(:invoice_items) { instance_double(Stripe::InvoiceItemService) }
  let(:client) do
    v1 = instance_double(
      Stripe::V1Services, prices: prices, subscriptions: subscriptions, invoices: invoices, invoice_items: invoice_items
    )
    instance_double(Stripe::StripeClient, v1: v1)
  end

  let(:price_records) do
    [
      price("price_monthly", 1000, "month"),
      price("price_yearly_large", 24_000, "year"),
      price("price_yearly_small", 12_000, "year"),
      price("price_tiered", nil, "month")
    ]
  end

  let(:subscription_records) do
    [
      { id: "sub_churned", ended_at: at(11, 12) },
      { id: "sub_reactivated_old", ended_at: at(8, 1) }
    ]
  end

  let(:invoice_records) do
    [
      # New: subscribed this month; the one-off line is not recurring revenue.
      invoice("cus_new", [line("sub_new", "price_monthly", 1000, at(11, 5), at(12, 5)),
                          line(nil, nil, 5000, at(11, 5), at(11, 5), parent: "invoice_item_details")]),
      # New: tiered price without a unit amount uses the line amount.
      invoice("cus_tiered", [line("sub_tiered", "price_tiered", 2500, at(11, 8), at(12, 8))]),
      # Expanded: the upgrade is still pending (see invoice items).
      invoice("cus_expanded", [line("sub_expanded", "price_monthly", 1000, at(9, 10), at(10, 10))]),
      invoice("cus_expanded", [line("sub_expanded", "price_monthly", 1000, at(10, 10), at(11, 10))]),
      invoice("cus_expanded", [line("sub_expanded", "price_monthly", 1000, at(11, 10), at(12, 10))]),
      # Contracted: yearly plan downgraded with invoiced prorations ($20/month to $10/month).
      invoice("cus_contracted", [line("sub_contracted", "price_yearly_large", 24_000, at(1, 1), at(1, 1, 2027))]),
      invoice("cus_contracted", [
                line("sub_contracted", "price_yearly_large", -3000, at(11, 12), at(1, 1, 2027),
                     proration: true, parent: "invoice_item_details"),
                line("sub_contracted", "price_yearly_small", 1500, at(11, 12), at(1, 1, 2027),
                     proration: true, parent: "invoice_item_details")
              ]),
      # Churned: the subscription ended before the end of the paid period.
      invoice("cus_churned", [line("sub_churned", "price_monthly", 1000, at(9, 25), at(10, 25))]),
      invoice("cus_churned", [line("sub_churned", "price_monthly", 1000, at(10, 25), at(11, 25))]),
      # Reactivated: paid in July, came back this month.
      invoice("cus_reactivated", [line("sub_reactivated_old", "price_monthly", 1000, at(7, 1), at(8, 1))]),
      invoice("cus_reactivated", [line("sub_reactivated", "price_monthly", 1000, at(11, 3), at(12, 3))]),
      # New in the previous month.
      invoice("cus_previous_new", [line("sub_previous_new", "price_monthly", 1000, at(10, 15), at(11, 15))]),
      invoice("cus_previous_new", [line("sub_previous_new", "price_monthly", 1000, at(11, 15), at(12, 15))]),
      # Ignored: trials are free and void invoices don't count.
      invoice("cus_trial", [line("sub_trial", "price_monthly", 0, at(11, 1), at(11, 15))]),
      invoice("cus_void", [line("sub_void", "price_monthly", 1000, at(11, 2), at(12, 2))], status: "void")
    ]
  end

  let(:pending_items) do
    [
      pending_item("cus_expanded", "sub_expanded", "price_monthly", -1000, 1, at(11, 15), at(12, 10)),
      pending_item("cus_expanded", "sub_expanded", "price_monthly", 3000, 3, at(11, 15), at(12, 10))
    ]
  end

  before do
    allow(Time).to receive(:now).and_return(Time.utc(2026, 11, 20))
    allow(Stripe::StripeClient).to receive(:new).with(api_key).and_return(client)
    allow(prices).to receive(:list).and_return(page(price_records))
    allow(subscriptions).to receive(:list).and_return(page(subscription_records))
    allow(invoices).to receive(:list).and_return(page(invoice_records))
    allow(invoice_items).to receive(:list).and_return(page(pending_items))
  end

  def at(month, day, year = 2026)
    Time.utc(year, month, day).to_i
  end

  def next_id(prefix)
    @next_id = (@next_id || 0) + 1
    "#{prefix}_#{@next_id}"
  end

  def page(data, has_more: false)
    Stripe::ListObject.construct_from(object: "list", data: data, has_more: has_more)
  end

  def price(id, unit_amount, interval)
    { id: id, object: "price", unit_amount_decimal: unit_amount&.to_s,
      recurring: { interval: interval, interval_count: 1 } }
  end

  def line(subscription, price, amount, starts_at, ends_at, proration: false, parent: "subscription_item_details",
           currency: "usd")
    details = subscription && { subscription: subscription, proration: proration }
    {
      id: next_id("il"), object: "line_item", amount: amount, currency: currency, quantity: 1,
      period: { start: starts_at, end: ends_at }, pricing: price && { price_details: { price: price } },
      parent: { type: parent, parent.to_sym => details }
    }
  end

  def invoice(customer, lines, status: "paid", more_lines: false)
    {
      id: next_id("in"), object: "invoice", customer: customer, status: status,
      lines: { object: "list", data: lines, has_more: more_lines }
    }
  end

  def pending_item(customer, subscription, price, amount, quantity, starts_at, ends_at)
    {
      id: next_id("ii"), object: "invoiceitem", customer: customer, amount: amount, currency: "usd", quantity: quantity,
      proration: true, period: { start: starts_at, end: ends_at }, pricing: { price_details: { price: price } },
      parent: { type: "subscription_details", subscription_details: { subscription: subscription } }
    }
  end

  it "calculates the current month statistics" do
    expect(statistics[:current_month]).to eq(
      revenue: { usd: { new: 3500, expanded: 2000, reactivated: 1000, churned: 1000, contracted: 1000 } },
      customers: { new: 2, expanded: 1, reactivated: 1, churned: 1, contracted: 1 }
    )
  end

  it "calculates the previous month statistics" do
    expect(statistics[:previous_month]).to eq(
      revenue: { usd: { new: 1000, expanded: 0, reactivated: 0, churned: 0, contracted: 0 } },
      customers: { new: 1, expanded: 0, reactivated: 0, churned: 0, contracted: 0 }
    )
  end

  it "only lists pending invoice items, recurring prices, and subscriptions of any status" do
    statistics

    expect(invoice_items).to have_received(:list).with(pending: true, limit: 100)
    expect(prices).to have_received(:list).with(type: "recurring", limit: 100)
    expect(subscriptions).to have_received(:list).with(status: "all", limit: 100)
  end

  it "normalizes yearly prices to monthly amounts" do
    allow(invoice_items).to receive(:list).and_return(page([]))
    allow(invoices).to receive(:list).and_return(
      page([invoice("cus_new", [line("sub_new", "price_yearly_small", 12_000, at(11, 5), at(11, 5, 2027))])])
    )

    expect(statistics[:current_month][:revenue][:usd][:new]).to eq(1000)
  end

  it "rounds monthly revenue to whole units of the currency" do
    allow(invoice_items).to receive(:list).and_return(page([]))
    allow(prices).to receive(:list).and_return(page([price("price_yearly", 1000, "year")]))
    allow(invoices).to receive(:list).and_return(
      page([invoice("cus_new", [line("sub_new", "price_yearly", 1000, at(11, 5), at(11, 5, 2027))])])
    )

    expect(statistics[:current_month][:revenue][:usd][:new]).to eq(83)
  end

  it "groups revenue by currency and counts customers across currencies" do
    allow(invoice_items).to receive(:list).and_return(page([]))
    allow(invoices).to receive(:list).and_return(
      page([
             invoice("cus_usd", [line("sub_usd", "price_monthly", 1000, at(11, 5), at(12, 5))]),
             invoice("cus_eur", [line("sub_eur", "price_monthly", 1000, at(11, 5), at(12, 5), currency: "eur")]),
             invoice("cus_eur_churned", [line("sub_churned", "price_monthly", 1000, at(10, 25), at(11, 25),
                                              currency: "eur")])
           ])
    )

    expect(statistics[:current_month]).to eq(
      revenue: {
        eur: { new: 1000, expanded: 0, reactivated: 0, churned: 1000, contracted: 0 },
        usd: { new: 1000, expanded: 0, reactivated: 0, churned: 0, contracted: 0 }
      },
      customers: { new: 2, expanded: 0, reactivated: 0, churned: 1, contracted: 0 }
    )
  end

  it "classifies a customer separately in each currency" do
    allow(invoice_items).to receive(:list).and_return(page([]))
    allow(invoices).to receive(:list).and_return(
      page([
             invoice("cus_switch", [line("sub_churned", "price_monthly", 1000, at(10, 25), at(11, 25))]),
             invoice("cus_switch", [line("sub_eur", "price_monthly", 1000, at(11, 5), at(12, 5), currency: "eur")])
           ])
    )

    result = statistics[:current_month]

    expect(result[:revenue]).to eq(
      eur: { new: 1000, expanded: 0, reactivated: 0, churned: 0, contracted: 0 },
      usd: { new: 0, expanded: 0, reactivated: 0, churned: 1000, contracted: 0 }
    )
    expect(result[:customers]).to include(new: 1, churned: 1)
  end

  it "has no revenue entries without recurring revenue" do
    allow(invoice_items).to receive(:list).and_return(page([]))
    allow(invoices).to receive(:list).and_return(page([]))

    expect(statistics[:current_month]).to eq(
      revenue: {}, customers: { new: 0, expanded: 0, reactivated: 0, churned: 0, contracted: 0 }
    )
  end

  it "retrieves inline prices, which are missing from the price list" do
    allow(invoice_items).to receive(:list).and_return(page([]))
    allow(invoices).to receive(:list).and_return(
      page([invoice("cus_new", [line("sub_new", "price_inline", 2000, at(11, 5), at(12, 5))])])
    )
    allow(prices).to receive(:retrieve).with("price_inline")
                                       .and_return(Stripe::Price.construct_from(price("price_inline", 2000, "month")))

    expect(statistics[:current_month][:revenue][:usd][:new]).to eq(2000)
    expect(prices).to have_received(:retrieve).once
  end

  it "follows pagination of lists and invoice lines" do
    first = invoice("cus_new", [line("sub_new", "price_monthly", 1000, at(11, 5), at(12, 5))])
    second = invoice("cus_tiered", [], more_lines: true)
    allow(invoice_items).to receive(:list).and_return(page([]))
    allow(invoices).to receive(:list).with(limit: 100).and_return(page([first], has_more: true))
    allow(invoices).to receive(:list).with(limit: 100, starting_after: first[:id]).and_return(page([second]))
    allow(line_items).to receive(:list).with(second[:id], limit: 100)
                                       .and_return(page([line("sub_tiered", "price_tiered", 2500, at(11, 8),
                                                              at(12, 8))]))

    expect(statistics[:current_month][:revenue][:usd][:new]).to eq(3500)
  end

  it "retries rate-limited requests" do
    attempts = 0
    allow(described_class).to receive(:sleep)
    allow(prices).to receive(:list) do
      attempts += 1
      raise Stripe::RateLimitError, "Too many requests" if attempts < 3

      page(price_records)
    end

    expect(statistics[:current_month][:customers][:new]).to eq(2)
    expect(described_class).to have_received(:sleep).twice
  end

  it "gives up after too many rate-limited requests" do
    allow(described_class).to receive(:sleep)
    allow(prices).to receive(:list).and_raise(Stripe::RateLimitError, "Too many requests")

    expect { statistics }.to raise_error(Stripe::RateLimitError)
    expect(prices).to have_received(:list).exactly(described_class::MAX_RETRIES + 1).times
  end

  it "uses the given API key" do
    statistics

    expect(Stripe::StripeClient).to have_received(:new).with(api_key)
  end

  it "requires an API key" do
    expect { described_class::Processor.new(api_key: "") }.to raise_error(SubscriptionsPulse::Error, /API key/)
    expect { described_class::Processor.new }.to raise_error(ArgumentError, /api_key/)
  end
end
