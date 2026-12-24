# frozen_string_literal: true

require "test_helper"

describe Riffer::Providers::DeepSeek do
  before { Riffer.config.deepseek.api_key = "secret" }
  after { reset_riffer_config! }

  it "reports the semconv provider name" do
    expect(Riffer::Providers::DeepSeek.semconv_provider_name).must_equal "deepseek"
  end

  it "sends the system prompt under the system role" do
    stub = stub_request(:post, "https://api.deepseek.com/responses").
      with(body: hash_including(input: [{ role: "system", content: "Be brief" }, { role: "user", content: "Hi" }])).
      to_return(status: 200, body: "{}")

    Riffer::Providers::DeepSeek.new.generate_text(prompt: "Hi", system: "Be brief", model: "vendor-model")

    assert_requested stub
  end
end
