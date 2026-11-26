# frozen_string_literal: true

module SubscriptionsPulse
  # Classifies monthly recurring revenue (MRR) movements for a period, independently of the payment processor.
  #
  # Input is a list of Segments, which add (or, when negative, remove) MRR to a customer during a time interval.
  #
  # Revenue is grouped by currency (lowercase symbols, e.g. :usd) and rounded to whole units. Amounts in
  # different currencies can't be compared, so a customer is classified separately in each of its currencies;
  # customer counts add those up.
  #
  # For each customer, the MRR at the start of the period is compared with the MRR at its end:
  # - new: no MRR at the start, MRR at the end, and no MRR ever before the period.
  # - reactivated: no MRR at the start, MRR at the end, and some MRR before the period.
  # - expanded / contracted: MRR at both ends, higher / lower at the end.
  # - churned: MRR at the start, none at the end.
  class Movements
    TYPES = %i[new expanded reactivated churned contracted].freeze

    def initialize(segments)
      @segments_by_customer = segments.group_by { [it.customer, it.currency.to_s.downcase.to_sym] }
      @currencies = @segments_by_customer.keys.map(&:last).uniq.sort
    end

    # Statistics for the month containing `now` (until `now`) and for the month before it, in UTC.
    def by_month(now)
      current_month = Time.utc(now.year, now.month)
      previous_month = (current_month - 1).then { Time.utc(it.year, it.month) }

      {
        current_month: for_period(current_month.to_i, now.to_i),
        previous_month: for_period(previous_month.to_i, current_month.to_i)
      }
    end

    def for_period(from, to)
      revenue = @currencies.to_h { [it, TYPES.to_h { [it, 0r] }] }
      customers = TYPES.to_h { [it, 0] }

      @segments_by_customer.each do |(_customer, currency), segments|
        type, amount = classify(segments, from, mrr_at(segments, from), mrr_at(segments, to))
        next unless type

        revenue[currency][type] += amount
        customers[type] += 1
      end

      { revenue: revenue.transform_values { it.transform_values(&:round) }, customers: customers }
    end

    private

    def classify(segments, from, before, after)
      if before.zero?
        return unless after.positive?

        [earlier_revenue?(segments, from) ? :reactivated : :new, after]
      elsif after.zero?
        [:churned, before]
      elsif after > before
        [:expanded, after - before]
      elsif after < before
        [:contracted, before - after]
      end
    end

    def mrr_at(segments, time)
      total = segments.sum(0r) { it.starts_at <= time && time < it.ends_at ? it.mrr : 0 }
      total.positive? ? total : 0r
    end

    def earlier_revenue?(segments, time)
      segments.any? { it.mrr.positive? && it.starts_at < time }
    end
  end
end
