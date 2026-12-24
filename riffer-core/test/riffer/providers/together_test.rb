# frozen_string_literal: true

require "test_helper"

describe Riffer::Providers::Together do
  before { Riffer.config.together.api_key = "secret" }
  after { reset_riffer_config! }

  def request_params(**options)
    messages = [Riffer::Messages::User.new("Hi")]
    Riffer::Providers::Together.new.send(:build_request_params, provider_request(messages, "vendor-model", options))
  end

  it "turns reasoning off with the vendor's own field" do
    expect(request_params(reasoning: "none").except(:messages, :model)).
      must_equal({ reasoning: { enabled: false } })
  end

  it "sends other reasoning levels as reasoning_effort" do
    expect(request_params(reasoning: "high").except(:messages, :model)).must_equal({ reasoning_effort: "high" })
  end

  def cached_tokens(usage)
    stub_request(:post, "https://api.together.ai/v1/chat/completions").
      to_return(status: 200, body: { usage: { prompt_tokens: 10, completion_tokens: 2, **usage } }.to_json)

    Riffer::Providers::Together.new.generate_text(prompt: "Hi", model: "vendor-model").token_usage.cache_read_tokens
  end

  it "reads cached tokens from prompt_tokens_details" do
    expect(cached_tokens(prompt_tokens_details: { cached_tokens: 4 })).must_equal 4
  end

  it "reads cached tokens reported beside the other counts" do
    expect(cached_tokens(cached_tokens: 4)).must_equal 4
  end
end
