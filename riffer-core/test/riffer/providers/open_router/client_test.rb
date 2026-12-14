# frozen_string_literal: true

require "test_helper"

describe Riffer::Providers::OpenRouter::Client do
  let(:url) { "https://openrouter.ai/api/v1/chat/completions" }

  it "posts to the OpenRouter API with a bearer key" do
    stub = stub_request(:post, url).
      with(headers: { "authorization" => "Bearer secret" }).
      to_return(status: 200, body: "{}")
    Riffer::Providers::OpenRouter::Client.new(api_key: "secret").post("chat/completions", {})

    assert_requested stub
  end

  it "reports an OpenRouter error by its message" do
    body = '{"error":{"message":"No cookie auth credentials found","code":401}}'
    stub_request(:post, url).to_return(status: 401, body: body)
    client = Riffer::Providers::OpenRouter::Client.new(api_key: "secret")
    error = expect { client.post("chat/completions", {}) }.must_raise Riffer::APIError

    expect(error.message).must_equal "OpenRouter API error (401): No cookie auth credentials found"
    expect([error.status, error.body]).must_equal [401, body]
  end

  it "keeps the API key out of inspect" do
    expect(Riffer::Providers::OpenRouter::Client.new(api_key: "sk-or-secret").inspect).wont_include "sk-or-secret"
  end
end
