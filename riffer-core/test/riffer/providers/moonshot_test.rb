# frozen_string_literal: true

require "test_helper"

describe Riffer::Providers::Moonshot do
  before { Riffer.config.moonshot.api_key = "secret" }
  after { reset_riffer_config! }

  it "reports the semconv provider name" do
    expect(Riffer::Providers::Moonshot.semconv_provider_name).must_equal "moonshot_ai"
  end

  it "takes images only as base64, and no documents" do
    image = Riffer::Messages::User::FilePart.new(url: "https://example.test/cat.png", media_type: "image/png")
    document = Riffer::Messages::User::FilePart.new(url: "https://example.test/a.pdf", media_type: "application/pdf")

    expect([image, document].map { |file| Riffer::Providers::Moonshot.new.file_delivery(file) }).
      must_equal %i[base64 unsupported]
  end

  it "sends empty content with a replayed message that only calls tools" do
    call = Riffer::Messages::Assistant::ToolCall.new(call_id: "call_1", name: "get_weather", arguments: "{}")
    messages = [
      Riffer::Messages::User.new("Weather?"),
      Riffer::Messages::Assistant.new("", tool_calls: [call]),
      Riffer::Messages::Tool.new("Sunny", tool_call_id: "call_1", name: "get_weather"),
    ]
    sent = nil
    stub_request(:post, "https://api.moonshot.ai/v1/chat/completions").
      with { |request| sent = JSON.parse(request.body) }.
      to_return(status: 200, body: "{}")

    Riffer::Providers::Moonshot.new.generate_text(messages: messages, model: "vendor-model")

    expect(sent["messages"].map { |message| message["content"] }).must_equal ["Weather?", "", "Sunny"]
  end
end
