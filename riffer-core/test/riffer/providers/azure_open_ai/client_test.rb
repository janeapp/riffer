# frozen_string_literal: true

require "test_helper"

describe Riffer::Providers::AzureOpenAI::Client do
  it "requires an endpoint" do
    expect { Riffer::Providers::AzureOpenAI::Client.new(api_key: "secret") }.must_raise ArgumentError
  end

  it "posts to the endpoint with a bearer key" do
    stub = stub_request(:post, "https://acme.openai.azure.com/openai/v1/responses").
      with(headers: { "authorization" => "Bearer secret" }).
      to_return(status: 200, body: "{}")
    client = Riffer::Providers::AzureOpenAI::Client.new(api_key: "secret", base_url: "https://acme.openai.azure.com/openai/v1/")
    client.post("responses", {})

    assert_requested stub
  end

  it "labels its errors Azure OpenAI" do
    stub_request(:post, "https://acme.openai.azure.com/openai/v1/responses").
      to_return(status: 401, body: '{"error":{"code":"401","message":"Access denied"}}')
    client = Riffer::Providers::AzureOpenAI::Client.new(api_key: "secret", base_url: "https://acme.openai.azure.com/openai/v1")
    error = expect { client.post("responses", {}) }.must_raise Riffer::APIError

    expect(error.message).must_equal "Azure OpenAI API error (401): Access denied"
  end
end
