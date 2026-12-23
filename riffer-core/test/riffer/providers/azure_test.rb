# frozen_string_literal: true

require "test_helper"

describe Riffer::Providers::Azure do
  let(:api_key) { ENV.fetch("AZURE_OPENAI_API_KEY", "test_api_key") }
  let(:endpoint) { ENV.fetch("AZURE_OPENAI_ENDPOINT", "https://test.openai.azure.com/") }

  before do
    Riffer.config.azure.api_key = api_key
    Riffer.config.azure.endpoint = endpoint
  end

  after do
    Riffer.config.azure.api_key = nil
    Riffer.config.azure.endpoint = nil
    Riffer.config.azure.client = nil
  end

  openai_env = { "OPENAI_API_KEY" => "sk-openai-secret", "OPENAI_BASE_URL" => "https://gateway.example/v1" }

  describe ".semconv_provider_name" do
    it "returns the semconv well-known value" do
      expect(Riffer::Providers::Azure.semconv_provider_name).must_equal "azure.ai.openai"
    end
  end

  describe "#initialize" do
    it "creates the provider" do
      provider = Riffer::Providers::Azure.new

      expect(provider).must_be_instance_of Riffer::Providers::Azure
    end

    it "is a subclass of OpenAI provider" do
      provider = Riffer::Providers::Azure.new

      expect(provider).must_be_kind_of Riffer::Providers::OpenAI
    end

    it "raises on unknown constructor options" do
      expect { Riffer::Providers::Azure.new(base_url: endpoint) }.must_raise ArgumentError
    end
  end

  describe "constructor arguments" do
    it "uses a client passed in over a configured one" do
      Riffer.config.azure.client = Object.new
      client = Object.new

      expect(Riffer::Providers::Azure.new(client: client).send(:client)).must_be_same_as client
    end

    it "ignores a configured client when given its own settings" do
      Riffer.config.azure.client = Object.new
      provider = Riffer::Providers::Azure.new(api_key: "own_key")

      expect(provider.send(:client)).wont_be_same_as Riffer.config.azure.client
    end

    it "sends constructor settings over configured ones" do
      stub = stub_request(:post, "https://own.example/v1/responses").
        with(headers: { "authorization" => "Bearer own_key" }).
        to_return(status: 200, body: "{}")
      provider = Riffer::Providers::Azure.new(api_key: "own_key", endpoint: "https://own.example/v1")

      provider.send(:client).post("responses", {})

      assert_requested stub
    end
  end

  describe "client resolution" do
    it "uses the configured client" do
      configured = Object.new
      Riffer.config.azure.client = configured

      expect(Riffer::Providers::Azure.new.send(:client)).must_be_same_as configured
    end

    it "ignores a client configured for the plain OpenAI provider" do
      Riffer.config.openai.client = Object.new

      expect(Riffer::Providers::Azure.new.send(:client)).must_be_instance_of Riffer::Providers::Azure::Client
    ensure
      Riffer.config.openai.client = nil
    end

    it "ignores credentials configured for the plain OpenAI provider" do
      Riffer.config.openai.base_url = "https://gateway.example/v1"
      stub = stub_request(:post, "#{endpoint.chomp('/')}/responses").
        with(headers: { "Authorization" => "Bearer #{api_key}" }).
        to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: '{"status":"completed"}')

      Riffer::Providers::Azure.new.generate_text(prompt: "Hi", model: "gpt-5-mini")

      assert_requested stub
    ensure
      Riffer.config.openai.base_url = nil
    end

    it "memoizes the client it builds" do
      provider = Riffer::Providers::Azure.new

      expect(provider.send(:client)).must_be_same_as provider.send(:client)
    end

    it "never falls back to OPENAI_API_KEY or OPENAI_BASE_URL" do
      Riffer.config.azure.api_key = nil

      with_env(openai_env.merge("AZURE_OPENAI_API_KEY" => nil)) do
        expect { Riffer::Providers::Azure.new.send(:client) }.must_raise ArgumentError
      end
    end

    it "raises without an endpoint" do
      Riffer.config.azure.endpoint = nil

      with_env("AZURE_OPENAI_ENDPOINT" => nil) do
        error = expect { Riffer::Providers::Azure.new.send(:client) }.must_raise Riffer::ArgumentError
        expect(error.message).must_include "AZURE_OPENAI_ENDPOINT"
      end
    end

    # Shaped like the openai gem's OpenAI::Client; the gem isn't a test dependency.
    it "raises a migration error naming its own client for an openai gem client" do
      Riffer.config.azure.client = Struct.new(:responses).new(nil)

      error = expect { Riffer::Providers::Azure.new.send(:client) }.must_raise Riffer::ArgumentError
      expect(error.message).must_include "Riffer::Providers::Azure::Client"
    end
  end

  describe "#generate_text" do
    describe "when prompt is provided" do
      it "returns an Assistant message" do
        VCR.use_cassette(
          "Riffer_Providers_Azure/_generate_text/when_prompt_is_provided/returns_an_Assistant_message",
        ) do
          provider = Riffer::Providers::Azure.new
          result = provider.generate_text(prompt: "Say hello", model: "gpt-5-mini")

          expect(result).must_be_instance_of Riffer::Messages::Assistant
        end
      end

      it "reports the model from the response" do
        VCR.use_cassette(
          "Riffer_Providers_Azure/_generate_text/when_prompt_is_provided/returns_an_Assistant_message",
        ) do
          result = Riffer::Providers::Azure.new.generate_text(prompt: "Say hello", model: "gpt-5-mini")

          expect(result.model).must_equal "gpt-5-mini"
        end
      end
    end

    describe "when system and prompt are provided" do
      it "returns an Assistant message" do
        VCR.use_cassette(
          "Riffer_Providers_Azure/_generate_text/when_system_and_prompt_are_provided/" \
          "returns_an_Assistant_message",
        ) do
          provider = Riffer::Providers::Azure.new
          params = { system: "Be concise", prompt: "Say hello", model: "gpt-5-mini" }
          result = provider.generate_text(**params)

          expect(result).must_be_instance_of Riffer::Messages::Assistant
        end
      end
    end

    describe "with a hash messages array" do
      it "returns an Assistant message" do
        VCR.use_cassette(
          "Riffer_Providers_Azure/_generate_text/with_a_hash_messages_array/returns_an_Assistant_message",
        ) do
          provider = Riffer::Providers::Azure.new
          messages = [
            { role: "system", content: "Be concise" },
            { role: "user", content: "Say hello" },
          ]
          result = provider.generate_text(messages: messages, model: "gpt-5-mini")

          expect(result).must_be_instance_of Riffer::Messages::Assistant
        end
      end
    end

    describe "structured output" do
      it "returns an Assistant message" do
        VCR.use_cassette("Riffer_Providers_Azure/_generate_text/structured_output/returns_structured_json") do
          provider = Riffer::Providers::Azure.new
          params = Riffer::Params.new
          params.required(:sentiment, :string)
          params.required(:score, :number)
          structured_output = Riffer::Agent::StructuredOutput.new(params)
          result = provider.generate_text(
            prompt: "Analyze the sentiment of the following text: 'I love this product, it is amazing!'",
            model: "gpt-5-mini",
            structured_output: structured_output,
          )

          expect(result).must_be_instance_of Riffer::Messages::Assistant
        end
      end

      it "returns valid JSON with expected keys" do
        VCR.use_cassette("Riffer_Providers_Azure/_generate_text/structured_output/returns_structured_json") do
          provider = Riffer::Providers::Azure.new
          params = Riffer::Params.new
          params.required(:sentiment, :string)
          params.required(:score, :number)
          structured_output = Riffer::Agent::StructuredOutput.new(params)
          result = provider.generate_text(
            prompt: "Analyze the sentiment of the following text: 'I love this product, it is amazing!'",
            model: "gpt-5-mini",
            structured_output: structured_output,
          )
          parsed = JSON.parse(result.content)

          expect(parsed.key?("sentiment")).must_equal true
        end
      end
    end
  end

  describe "tags" do
    it "inherits the OpenAI mapping: tags to metadata and user_id to safety_identifier" do
      provider = Riffer::Providers::Azure.new
      messages = [Riffer::Messages::User.new("Hello")]
      params = provider.send(
        :build_request_params,
        provider_request(
          messages,
          "gpt-5-mini",
          { tags: { "team" => "growth", "user_id" => "u_1" } },
        ),
      )

      expect(
        [params[:metadata],
         params[:safety_identifier],],
      ).must_equal([{ "team" => "growth", "user_id" => "u_1" }, "u_1"])
    end
  end

  describe "#stream_text" do
    describe "when prompt is provided" do
      it "returns an Enumerator" do
        VCR.use_cassette("Riffer_Providers_Azure/_stream_text/when_prompt_is_provided/yields_stream_events") do
          provider = Riffer::Providers::Azure.new
          result = provider.stream_text(prompt: "Say hello", model: "gpt-5-mini")

          expect(result).must_be_instance_of Enumerator
        end
      end

      it "yields stream events" do
        VCR.use_cassette("Riffer_Providers_Azure/_stream_text/when_prompt_is_provided/yields_stream_events") do
          provider = Riffer::Providers::Azure.new
          events = provider.stream_text(prompt: "Say hello", model: "gpt-5-mini").to_a

          expect(events).wont_be_empty
        end
      end

      it "yields TextDelta events" do
        VCR.use_cassette("Riffer_Providers_Azure/_stream_text/when_prompt_is_provided/yields_TextDelta_events") do
          provider = Riffer::Providers::Azure.new
          events = provider.stream_text(prompt: "Say hello", model: "gpt-5-mini").to_a
          deltas = events.grep(Riffer::StreamEvents::TextDelta)

          expect(deltas).wont_be_empty
        end
      end

      it "yields TextDone event" do
        VCR.use_cassette("Riffer_Providers_Azure/_stream_text/when_prompt_is_provided/yields_TextDone_event") do
          provider = Riffer::Providers::Azure.new
          events = provider.stream_text(prompt: "Say hello", model: "gpt-5-mini").to_a
          done = events.find { |e| e.is_a?(Riffer::StreamEvents::TextDone) }

          expect(done).wont_be_nil
        end
      end
    end
  end

  describe "tool calling" do
    let(:weather_tool) do
      stub_tool("GetWeather") do
        description "Get the current weather for a city"
        params do
          required :city, :string, description: "The city name"
        end
      end
    end

    describe "#generate_text with tools" do
      it "returns tool_calls" do
        VCR.use_cassette("Riffer_Providers_Azure/tool_calling/_generate_text/returns_tool_calls") do
          provider = Riffer::Providers::Azure.new
          result = provider.generate_text(
            prompt: "What is the weather in Toronto?",
            model: "gpt-5-mini",
            tools: [weather_tool],
          )

          expect(result.tool_calls).wont_be_empty
        end
      end

      it "returns correct tool name" do
        VCR.use_cassette("Riffer_Providers_Azure/tool_calling/_generate_text/returns_tool_calls") do
          provider = Riffer::Providers::Azure.new
          result = provider.generate_text(
            prompt: "What is the weather in Toronto?",
            model: "gpt-5-mini",
            tools: [weather_tool],
          )

          expect(result.tool_calls.first.name).must_equal "get_weather"
        end
      end
    end

    describe "#stream_text with tools" do
      it "yields ToolCallDone event" do
        VCR.use_cassette("Riffer_Providers_Azure/tool_calling/_stream_text/yields_tool_call_done") do
          provider = Riffer::Providers::Azure.new
          events = provider.stream_text(
            prompt: "What is the weather in Toronto?",
            model: "gpt-5-mini",
            tools: [weather_tool],
          ).to_a
          tool_done = events.find { |e| e.is_a?(Riffer::StreamEvents::ToolCallDone) }

          expect(tool_done).wont_be_nil
        end
      end
    end
  end

  describe "reasoning level" do
    let(:provider) { Riffer::Providers::Azure.new }

    it "inherits the OpenAI mapping" do
      expect(provider.send(:default_reasoning_options, :off)).must_equal({ reasoning: "none" })
    end
  end

  describe "usage" do
    describe "#generate_text returns usage" do
      it "includes usage in the response" do
        VCR.use_cassette("Riffer_Providers_Azure/usage/_generate_text/includes_usage") do
          provider = Riffer::Providers::Azure.new
          result = provider.generate_text(prompt: "Say hello", model: "gpt-5-mini")

          expect(result.token_usage).wont_be_nil
        end
      end

      it "includes input_tokens" do
        VCR.use_cassette("Riffer_Providers_Azure/usage/_generate_text/includes_usage") do
          provider = Riffer::Providers::Azure.new
          result = provider.generate_text(prompt: "Say hello", model: "gpt-5-mini")

          expect(result.token_usage.input_tokens).must_be :>, 0
        end
      end

      it "includes output_tokens" do
        VCR.use_cassette("Riffer_Providers_Azure/usage/_generate_text/includes_usage") do
          provider = Riffer::Providers::Azure.new
          result = provider.generate_text(prompt: "Say hello", model: "gpt-5-mini")

          expect(result.token_usage.output_tokens).must_be :>, 0
        end
      end
    end

    describe "#stream_text yields TokenUsageDone" do
      it "yields TokenUsageDone event" do
        VCR.use_cassette("Riffer_Providers_Azure/usage/_stream_text/yields_usage_done") do
          provider = Riffer::Providers::Azure.new
          events = provider.stream_text(prompt: "Say hello", model: "gpt-5-mini").to_a
          usage_done = events.find { |e| e.is_a?(Riffer::StreamEvents::TokenUsageDone) }

          expect(usage_done).wont_be_nil
        end
      end
    end
  end
end
