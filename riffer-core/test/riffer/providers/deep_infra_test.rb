# frozen_string_literal: true

require "test_helper"

describe Riffer::Providers::DeepInfra do
  it "reports the semconv provider name" do
    expect(Riffer::Providers::DeepInfra.semconv_provider_name).must_equal "deepinfra"
  end
end
