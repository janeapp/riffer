# frozen_string_literal: true

require "test_helper"

describe Riffer::Providers::ZAI do
  before { Riffer.config.zai.api_key = "secret" }
  after { reset_riffer_config! }

  it "streams without stream_options, which Z.ai doesn't document" do
    sent = nil
    stub_request(:post, "https://api.z.ai/api/paas/v4/chat/completions").
      with { |request| sent = JSON.parse(request.body) }.
      to_return(status: 200, body: "data: [DONE]\n\n")

    Riffer::Providers::ZAI.new.stream_text(prompt: "Hi", model: "vendor-model").to_a

    expect(sent.keys).must_equal %w[model messages stream]
  end
end
