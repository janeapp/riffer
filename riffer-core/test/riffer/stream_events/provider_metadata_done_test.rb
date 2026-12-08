# frozen_string_literal: true

require "test_helper"

describe Riffer::StreamEvents::ProviderMetadataDone do
  describe "#initialize" do
    it "sets the provider_metadata" do
      event = Riffer::StreamEvents::ProviderMetadataDone.new(provider_metadata: { "upstream" => "us-east-1" })

      expect(event.provider_metadata).must_equal({ "upstream" => "us-east-1" })
    end

    it "sets default role to assistant" do
      event = Riffer::StreamEvents::ProviderMetadataDone.new(provider_metadata: {})

      expect(event.role).must_equal :assistant
    end

    it "raises on a non-String key or value" do
      event = Riffer::StreamEvents::ProviderMetadataDone

      expect { event.new(provider_metadata: { upstream: "us-east-1" }) }.must_raise(Riffer::ArgumentError)
      expect { event.new(provider_metadata: { "attempt" => 2 }) }.must_raise(Riffer::ArgumentError)
    end
  end

  describe "#to_h" do
    it "returns hash with role and provider_metadata" do
      event = Riffer::StreamEvents::ProviderMetadataDone.new(provider_metadata: { "upstream" => "us-east-1" })

      expect(event.to_h).must_equal({ role: :assistant, provider_metadata: { "upstream" => "us-east-1" } })
    end
  end
end
