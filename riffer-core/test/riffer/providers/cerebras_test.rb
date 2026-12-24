# frozen_string_literal: true

require "test_helper"

describe Riffer::Providers::Cerebras do
  it "takes images only as base64, and no documents" do
    image = Riffer::Messages::User::FilePart.new(url: "https://example.test/cat.png", media_type: "image/png")
    document = Riffer::Messages::User::FilePart.new(url: "https://example.test/a.pdf", media_type: "application/pdf")

    expect([image, document].map { |file| Riffer::Providers::Cerebras.new.file_delivery(file) }).
      must_equal %i[base64 unsupported]
  end
end
