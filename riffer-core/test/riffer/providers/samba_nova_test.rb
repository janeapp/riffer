# frozen_string_literal: true

require "test_helper"

describe Riffer::Providers::SambaNova do
  it "reports the semconv provider name" do
    expect(Riffer::Providers::SambaNova.semconv_provider_name).must_equal "sambanova"
  end

  it "takes images only as base64, and no documents" do
    image = Riffer::Messages::User::FilePart.new(url: "https://example.test/cat.png", media_type: "image/png")
    document = Riffer::Messages::User::FilePart.new(url: "https://example.test/a.pdf", media_type: "application/pdf")

    expect([image, document].map { |file| Riffer::Providers::SambaNova.new.file_delivery(file) }).
      must_equal %i[base64 unsupported]
  end

  def request_params(**options)
    messages = [Riffer::Messages::User.new("Hi")]
    Riffer::Providers::SambaNova.new.send(:build_request_params, provider_request(messages, "vendor-model", options))
  end

  it "turns reasoning off with the vendor's own field" do
    expect(request_params(reasoning: "none").except(:messages, :model)).
      must_equal({ chat_template_kwargs: { enable_thinking: false } })
  end

  it "sends other reasoning levels as reasoning_effort" do
    expect(request_params(reasoning: "high").except(:messages, :model)).must_equal({ reasoning_effort: "high" })
  end
end
