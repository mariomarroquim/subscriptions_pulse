# frozen_string_literal: true

RSpec.describe SubscriptionsPulse do
  it "has a version number" do
    expect(SubscriptionsPulse::VERSION).not_to be_nil
  end

  it "defines a base error class" do
    expect(SubscriptionsPulse::Error).to be < StandardError
  end
end
