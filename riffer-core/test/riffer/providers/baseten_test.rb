# frozen_string_literal: true

require "test_helper"

describe Riffer::Providers::Baseten do
  before { Riffer.config.baseten.api_key = "secret" }
  after { reset_riffer_config! }

  it "asks for usage once per stream, not in every chunk" do
    stub = stub_request(:post, "https://inference.baseten.co/v1/chat/completions").
      with(body: hash_including(stream_options: { include_usage: true, continuous_usage_stats: false })).
      to_return(status: 200, body: "data: [DONE]\n\n")

    Riffer::Providers::Baseten.new.stream_text(prompt: "Hi", model: "vendor-model").to_a

    assert_requested stub
  end
end
