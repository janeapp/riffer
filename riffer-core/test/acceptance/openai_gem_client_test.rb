# frozen_string_literal: true

require "acceptance/acceptance_helper"

describe "Acceptance: openai through the openai gem" do
  before { Riffer.config.openai.api_key = ENV.fetch("OPENAI_API_KEY", "test_api_key") }
  after { Riffer.config.openai.api_key = nil }

  let(:provider) { Riffer::Providers::OpenAI.new }
  let(:model) { acceptance_setting(:openai, :model) }

  def replay(name, mode, **kwargs)
    acceptance_cassette("#{name}_#{mode}") do
      allow_deprecations do
        call_provider(provider, mode, model: model, **kwargs)
      end
    end
  end

  it "reports the deprecation" do
    acceptance_cassette("text/openai/prompt_generate") do
      error = expect { provider.generate_text(prompt: "Hi", model: model) }.must_raise Riffer::DeprecationError
      expect(error.message).must_include "config.future.openai_http_client"
    end
  end

  ACCEPTANCE_MODES.each do |mode|
    it "answers a prompt (#{mode})" do
      message = replay("text/openai/prompt", mode, prompt: "Reply with the word pong and nothing else.")

      expect(message.content.downcase).must_include "pong"
      expect(message.finish_reason).must_equal :stop
      expect(message.model).must_equal model
    end

    it "calls one tool (#{mode})" do
      message = replay(
        "tool_calling/openai/one_call",
        mode,
        prompt: "What is the weather in Toronto?",
        tools: [acceptance_weather_tool],
      )

      expect(message.tool_calls.map(&:name)).must_equal ["get_weather"]
      expect(JSON.parse(message.tool_calls.first.arguments)).must_equal({ "city" => "Toronto" })
    end

    it "answers from a web search (#{mode})" do
      prompt = "What is the latest stable Ruby version? Answer in one sentence."
      message = replay("web_search/openai/answer", mode, prompt: prompt, web_search: true)

      expect(message.content).must_include "Ruby"
    end

    it "finishes with :length at the token limit (#{mode})" do
      token_limit = acceptance_setting(:openai, :token_limit_options)
      message = replay("finish_reasons/openai/length", mode, prompt: "Write a 500-word essay about the sea.",
                                                             **token_limit,)

      expect(message.finish_reason).must_equal :length
    end

    it "raises the gem's error class for invalid credentials (#{mode})" do
      Riffer.config.openai.api_key = "invalid-api-key"

      acceptance_cassette("errors/openai/invalid_credentials_#{mode}") do
        allow_deprecations do
          expect { call_provider(provider, mode, prompt: "Say hello", model: model) }.
            must_raise OpenAI::Errors::AuthenticationError
        end
      end
    end
  end
end
