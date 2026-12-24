# frozen_string_literal: true

require "test_helper"

describe Riffer::Providers::MiniMax do
  before { Riffer.config.minimax.api_key = "secret" }
  after { reset_riffer_config! }

  it "reports the semconv provider name" do
    expect(Riffer::Providers::MiniMax.semconv_provider_name).must_equal "minimax"
  end

  describe "when a successful response carries an error" do
    let(:error_body) { { choices: nil, base_resp: { status_code: 1008, status_msg: "insufficient balance" } } }

    def stub_api(body)
      stub_request(:post, "https://api.minimax.io/v1/chat/completions").to_return(status: 200, body: body)
    end

    it "raises it when generating" do
      stub_api(error_body.to_json)
      error = expect do
        Riffer::Providers::MiniMax.new.generate_text(prompt: "Hi", model: "vendor-model")
      end.must_raise Riffer::APIError

      expect(error.message).must_equal "MiniMax API error (1008): insufficient balance"
    end

    it "raises it when streaming" do
      stub_api("data: #{error_body.to_json}\n\n")
      error = expect do
        Riffer::Providers::MiniMax.new.stream_text(prompt: "Hi", model: "vendor-model").to_a
      end.must_raise Riffer::APIError

      expect(error.message).must_equal "MiniMax API error (1008): insufficient balance"
    end

    it "accepts a zero status_code" do
      choices = [{ finish_reason: "stop", message: { role: "assistant", content: "Hello" } }]
      stub_api({ choices: choices, base_resp: { status_code: 0, status_msg: "" } }.to_json)

      expect(Riffer::Providers::MiniMax.new.generate_text(prompt: "Hi", model: "vendor-model").content).
        must_equal "Hello"
    end
  end
end
