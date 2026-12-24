# frozen_string_literal: true

require "test_helper"

describe Riffer::Providers::Mistral do
  it "reports the semconv provider name" do
    expect(Riffer::Providers::Mistral.semconv_provider_name).must_equal "mistral_ai"
  end
end
