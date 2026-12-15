# frozen_string_literal: true

require "test_helper"

describe Riffer::Providers::OpenAI::Client do
  let(:url) { "https://api.openai.com/v1/responses" }

  it "posts to the OpenAI API with a bearer key" do
    stub = stub_request(:post, url).
      with(headers: { "authorization" => "Bearer secret" }).
      to_return(status: 200, body: "{}")
    Riffer::Providers::OpenAI::Client.new(api_key: "secret").post("responses", {})

    assert_requested stub
  end

  it "sends the headers it was given" do
    headers = { "openai-project" => "proj-1" }
    stub = stub_request(:post, url).with(headers: headers).to_return(status: 200, body: "{}")
    Riffer::Providers::OpenAI::Client.new(api_key: "secret", headers: headers).post("responses", {})

    assert_requested stub
  end

  it "joins the path to a base_url with or without a trailing slash" do
    stub = stub_request(:post, "https://gateway.example.test/v1/responses").to_return(status: 200, body: "{}")

    %w[https://gateway.example.test/v1 https://gateway.example.test/v1/].each do |base_url|
      Riffer::Providers::OpenAI::Client.new(api_key: "secret", base_url: base_url).post("responses", {})
    end

    assert_requested stub, times: 2
  end

  it "reports an OpenAI error by its message" do
    body = '{"error":{"message":"Incorrect API key provided","type":"invalid_request_error","code":"invalid_api_key"}}'
    stub_request(:post, url).to_return(status: 401, body: body)
    client = Riffer::Providers::OpenAI::Client.new(api_key: "secret")
    error = expect { client.post("responses", {}) }.must_raise Riffer::APIError

    expect(error.message).must_equal "OpenAI API error (401): Incorrect API key provided"
    expect([error.status, error.body]).must_equal [401, body]
  end

  it "names the vendor it was given in error messages" do
    base_url = "https://api.groq.com/openai/v1"
    stub_request(:post, "#{base_url}/chat/completions").
      to_return(status: 401, body: '{"error":{"message":"Invalid API Key"}}')
    client = Riffer::Providers::OpenAI::Client.new(api_key: "secret", base_url: base_url, label: "Groq")
    error = expect { client.post("chat/completions", {}) }.must_raise Riffer::APIError

    expect(error.message).must_equal "Groq API error (401): Invalid API Key"
  end

  it "keeps the API key out of inspect" do
    expect(Riffer::Providers::OpenAI::Client.new(api_key: "sk-secret").inspect).wont_include "sk-secret"
  end
end
