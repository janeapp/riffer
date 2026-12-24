# frozen_string_literal: true

require "test_helper"

describe Riffer::Providers::XAI do
  before { Riffer.config.xai.api_key = "secret" }
  after { reset_riffer_config! }

  it "reports the semconv provider name" do
    expect(Riffer::Providers::XAI.semconv_provider_name).must_equal "x_ai"
  end

  it "sends the system prompt under the system role" do
    stub = stub_request(:post, "https://api.grok.com/v1/responses").
      with(body: hash_including(input: [{ role: "system", content: "Be brief" }, { role: "user", content: "Hi" }])).
      to_return(status: 200, body: "{}")

    Riffer::Providers::XAI.new.generate_text(prompt: "Hi", system: "Be brief", model: "vendor-model")

    assert_requested stub
  end
end
