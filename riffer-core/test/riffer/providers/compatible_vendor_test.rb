# frozen_string_literal: true

require "test_helper"

describe Riffer::Providers::CompatibleVendor do
  sse = ->(events) { events.map { |event| "event: #{event[:type]}\ndata: #{event.to_json}\n\n" }.join }

  apis = {
    Riffer::Providers::OpenAICompatible::ChatCompletionsAPI => {
      path: "chat/completions",
      text: { choices: [{ finish_reason: "stop", message: { role: "assistant", content: "Hello" } }] },
      tool_call: {
        choices: [
          {
            finish_reason: "tool_calls",
            message: {
              role: "assistant",
              tool_calls: [
                { id: "call_1", type: "function", function: { name: "get_weather", arguments: '{"city":"Toronto"}' } },
              ],
            },
          },
        ],
      },
      stream: [
        { choices: [{ index: 0, delta: { content: "Hello" } }] },
        { choices: [{ index: 0, delta: {}, finish_reason: "stop" }] },
      ].map { |chunk| "data: #{chunk.to_json}\n\n" }.push("data: [DONE]\n\n").join,
    },
    Riffer::Providers::OpenAICompatible::ResponsesAPI => {
      path: "responses",
      text: {
        status: "completed",
        output: [{ type: "message", role: "assistant", content: [{ type: "output_text", text: "Hello" }] }],
      },
      tool_call: {
        status: "completed",
        output: [{ type: "function_call", call_id: "call_1", name: "get_weather", arguments: '{"city":"Toronto"}' }],
      },
      stream: sse.call(
        [
          { type: "response.output_text.delta", delta: "Hello" },
          { type: "response.completed", response: { status: "completed" } },
        ],
      ),
    },
    Riffer::Providers::AnthropicCompatible::MessagesAPI => {
      path: "v1/messages",
      text: { stop_reason: "end_turn", content: [{ type: "text", text: "Hello" }] },
      tool_call: {
        stop_reason: "tool_use",
        content: [{ type: "tool_use", id: "call_1", name: "get_weather", input: { city: "Toronto" } }],
      },
      stream: sse.call(
        [
          { type: "message_start", message: { content: [], usage: { input_tokens: 3, output_tokens: 1 } } },
          { type: "content_block_start", index: 0, content_block: { type: "text", text: "" } },
          { type: "content_block_delta", index: 0, delta: { type: "text_delta", text: "Hello" } },
          { type: "content_block_stop", index: 0 },
          { type: "message_delta", delta: { stop_reason: "end_turn" }, usage: { output_tokens: 2 } },
          { type: "message_stop" },
        ],
      ),
    },
  }

  examples = {
    example_chat_completions: Riffer::Providers::OpenAICompatible::ChatCompletionsAPI,
    example_responses: Riffer::Providers::OpenAICompatible::ResponsesAPI,
    example_messages: Riffer::Providers::AnthropicCompatible::MessagesAPI,
  }.to_h do |key, base|
    provider_class = Class.new(base) do
      include Riffer::Providers::CompatibleVendor

      private

      define_method(:vendor_key) { key }

      def vendor_name = "Example"

      def default_base_url = "https://llm.example.test/api"
    end
    [key, provider_class]
  end

  built_in = Riffer::Providers::Repository::REPO.transform_values(&:call).select do |_key, provider_class|
    provider_class.include?(Riffer::Providers::CompatibleVendor)
  end

  before do
    examples.each do |key, provider_class|
      section = Riffer::Config::CompatibleVendor.new
      Riffer.config.define_singleton_method(key) { section }
      Riffer::Providers::Repository.register(key) { provider_class }
    end
  end

  after do
    examples.each_key { |key| Riffer::Providers::Repository.unregister(key) }
    reset_riffer_config!
  end

  { **examples, **built_in }.each do |key, provider_class|
    api = apis.find { |base, _| provider_class < base }.last

    describe "#{key} provider" do
      let(:config) { Riffer.config.public_send(key) }
      let(:vendor_name) { provider_class.new.send(:vendor_name) }
      let(:api_key_env) { provider_class.new.send(:api_key_env) }
      let(:url) { "#{provider_class.new.send(:default_base_url)}/#{api[:path]}" }
      let(:agent) { Class.new(Riffer::Agent) { model "#{key}/vendor-model" }.new }

      def stub_api(url, body, api_key: "config_key")
        stub_request(:post, url).
          with(headers: { "authorization" => "Bearer #{api_key}" }, body: hash_including(model: "vendor-model")).
          to_return(status: 200, body: body.is_a?(String) ? body : body.to_json)
      end

      it "generates through its model prefix and config key" do
        config.api_key = "config_key"
        stub_api(url, api[:text])

        expect(agent.generate("Hi").content).must_equal "Hello"
      end

      it "streams through its model prefix and config key" do
        config.api_key = "config_key"
        stub_api(url, api[:stream])

        expect(agent.stream("Hi").grep(Riffer::StreamEvents::TextDone).map(&:content)).must_equal ["Hello"]
      end

      it "returns tool calls" do
        config.api_key = "config_key"
        stub_api(url, api[:tool_call])
        tool = stub_tool("GetWeather") do
          description "Gets the weather"
          params { required :city, :string }
        end

        message = provider_class.new.generate_text(prompt: "Weather?", model: "vendor-model", tools: [tool])

        expect(message.tool_calls.map { |call| [call.name, JSON.parse(call.arguments)] }).
          must_equal [["get_weather", { "city" => "Toronto" }]]
      end

      it "reads its API key from the environment" do
        stub_api(url, api[:text], api_key: "env_key")

        with_env(api_key_env => "env_key") { expect(agent.generate("Hi").content).must_equal "Hello" }
      end

      it "sends requests to a configured base_url" do
        config.api_key = "config_key"
        config.base_url = "https://eu.example.test"
        stub_api("https://eu.example.test/#{api[:path]}", api[:text])

        expect(agent.generate("Hi").content).must_equal "Hello"
      end

      it "uses constructor settings over configured ones" do
        config.api_key = "config_key"
        config.base_url = "https://eu.example.test"
        config.client = Object.new
        stub_api("https://own.example.test/#{api[:path]}", api[:text], api_key: "own_key")
        provider = provider_class.new(api_key: "own_key", base_url: "https://own.example.test")

        expect(provider.generate_text(prompt: "Hi", model: "vendor-model").content).must_equal "Hello"
      end

      it "uses a configured client" do
        config.client = Object.new

        expect(provider_class.new.send(:client)).must_be_same_as config.client
      end

      it "names its own settings when it has no API key, whatever other vendors' keys are set" do
        with_env(api_key_env => nil, "OPENAI_API_KEY" => "openai_key", "ANTHROPIC_API_KEY" => "anthropic_key") do
          error = expect { agent.generate("Hi") }.must_raise Riffer::ArgumentError

          expect(error.message).must_equal(
            "#{vendor_name} requires an API key: pass api_key:, or set config.#{key}.api_key or #{api_key_env}",
          )
        end
      end

      it "names the vendor in API errors" do
        config.api_key = "config_key"
        stub_request(:post, url).to_return(status: 401, body: '{"error":{"message":"Invalid key"}}')
        error = expect { agent.generate("Hi") }.must_raise Riffer::APIError

        expect(error.message).must_equal "#{vendor_name} API error (401): Invalid key"
      end
    end
  end

  it "tags reasoning as the vendor's own" do
    item = { type: "reasoning", id: "rs_1", summary: [], encrypted_content: "enc" }
    parts = examples[:example_responses].new.send(:build_reasoning_parts, item)

    expect(parts.map(&:format)).must_equal ["example_responses-v1"]
  end

  %i[vendor_key vendor_name default_base_url].each do |hook|
    it "requires a provider to define ##{hook}" do
      bare = Class.new(Riffer::Providers::OpenAICompatible::ChatCompletionsAPI) do
        include Riffer::Providers::CompatibleVendor
      end

      expect { bare.new.send(hook) }.must_raise NotImplementedError
    end
  end
end
