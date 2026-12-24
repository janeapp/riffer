# frozen_string_literal: true

require "test_helper"

describe Riffer::Providers::Novita do
  before { Riffer.config.novita.api_key = "secret" }
  after { reset_riffer_config! }

  it "asks for reasoning apart from the answer" do
    stub = stub_request(:post, "https://api.novita.ai/openai/v1/chat/completions").
      with(body: hash_including(separate_reasoning: true)).
      to_return(status: 200, body: "{}")

    Riffer::Providers::Novita.new.generate_text(prompt: "Hi", model: "vendor-model")

    assert_requested stub
  end

  def request_params(**options)
    messages = [Riffer::Messages::User.new("Hi")]
    Riffer::Providers::Novita.new.send(:build_request_params, provider_request(messages, "vendor-model", options))
  end

  it "turns reasoning off with the vendor's own field" do
    expect(request_params(reasoning: "none").except(:messages, :model)).
      must_equal({ enable_thinking: false })
  end

  it "sends other reasoning levels as reasoning_effort" do
    expect(request_params(reasoning: "high").except(:messages, :model)).must_equal({ reasoning_effort: "high" })
  end
end
