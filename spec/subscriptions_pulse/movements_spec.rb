# frozen_string_literal: true

# Processor-independent: works on plain Segments.
RSpec.describe SubscriptionsPulse::Movements do
  let(:now) { Time.utc(2026, 11, 20) }

  def at(month, day, year = 2026)
    Time.utc(year, month, day).to_i
  end

  def segment(customer, starts_at, ends_at, mrr, currency: "usd")
    SubscriptionsPulse::Segment.new(customer: customer, currency: currency, starts_at: starts_at, ends_at: ends_at,
                                    mrr: mrr.to_r)
  end

  def current_month(*segments)
    described_class.new(segments).by_month(now)[:current_month]
  end

  it "classifies each kind of movement" do
    result = current_month(
      segment("new", at(11, 5), at(12, 5), 1000),
      segment("expanded", at(10, 10), at(12, 10), 1000), segment("expanded", at(11, 15), at(12, 10), 500),
      segment("contracted", at(10, 10), at(12, 10), 3000), segment("contracted", at(11, 15), at(12, 10), -1000),
      segment("churned", at(10, 1), at(11, 10), 700),
      segment("reactivated", at(7, 1), at(8, 1), 1000), segment("reactivated", at(11, 3), at(12, 3), 1200),
      segment("unchanged", at(10, 1), at(12, 1), 1000)
    )

    expect(result).to eq(
      revenue: { usd: { new: 1000, expanded: 500, reactivated: 1200, churned: 700, contracted: 1000 } },
      customers: { new: 1, expanded: 1, reactivated: 1, churned: 1, contracted: 1 }
    )
  end

  it "calculates the previous month until the start of the current one" do
    result = described_class.new([segment("new", at(10, 15), at(12, 15), 1000)]).by_month(now)

    expect(result[:previous_month][:customers][:new]).to eq(1)
    expect(result[:current_month][:customers][:new]).to eq(0)
  end

  it "groups revenue by currency and counts customers across currencies" do
    result = current_month(
      segment("a", at(11, 5), at(12, 5), 1000), segment("b", at(11, 5), at(12, 5), 900, currency: "EUR")
    )

    expect(result[:revenue].keys).to eq(%i[eur usd])
    expect(result[:revenue][:eur][:new]).to eq(900)
    expect(result[:customers][:new]).to eq(2)
  end

  it "rounds revenue to whole units" do
    expect(current_month(segment("a", at(11, 5), at(12, 5), Rational(1000, 12)))[:revenue][:usd][:new]).to eq(83)
  end

  it "has no revenue entries without segments" do
    expect(current_month[:revenue]).to eq({})
  end
end
