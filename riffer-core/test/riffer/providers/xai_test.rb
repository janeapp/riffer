# frozen_string_literal: true

require "test_helper"

describe Riffer::Providers::XAI do
  it "reports the semconv provider name" do
    expect(Riffer::Providers::XAI.semconv_provider_name).must_equal "x_ai"
  end
end
