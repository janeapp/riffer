# frozen_string_literal: true

require "test_helper"

describe "provider_metadata on the wire" do
  let(:messages) do
    [
      Riffer::Messages::User.new("Hi"),
      Riffer::Messages::Assistant.new("Hello", provider_metadata: { "riffer_metadata_key" => "riffer_metadata_value" }),
      Riffer::Messages::User.new("Again"),
    ]
  end

  (Riffer::Providers::Repository::REPO.keys - [:mock]).each do |key|
    it "is not sent by #{key}" do
      provider = Riffer::Providers::Repository.find(key).new

      params = provider.send(:build_request_params, provider_request(messages, "riffer-1", {}))

      expect(params.inspect).wont_include "riffer_metadata"
    end
  end
end
