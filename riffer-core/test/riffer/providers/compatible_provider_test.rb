# frozen_string_literal: true

require "test_helper"

describe "compatible providers" do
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
      private

      define_method(:config_key) { key }

      def label = "Example"

      def default_base_url = "https://llm.example.test/api"
    end
    [key, provider_class]
  end

  built_in = Riffer::Providers::Repository::REPO.transform_values(&:call).select do |_key, provider_class|
    apis.keys.any? { |base| provider_class < base } && provider_class.new.send(:config_key)
  end

  before do
    examples.each do |key, provider_class|
      section = Riffer::Config::Provider.new
      Riffer.config.define_singleton_method(key) { section }
      Riffer::Providers::Repository.register(key) { provider_class }
    end
  end

  after do
    examples.each_key { |key| Riffer::Providers::Repository.unregister(key) }
    reset_riffer_config!
  end

  shared_setup = { **examples, **built_in }.to_h do |key, provider_class|
    provider = provider_class.new
    label = provider.send(:label)
    api_key_env = provider.send(:api_key_env)
    settings = {
      provider_class: provider_class,
      label: label,
      api_key_env: api_key_env,
      base_url: provider.send(:default_base_url),
      base_url_setting: :base_url,
      required_config: {},
      missing_key_error: "#{label} requires an API key: pass api_key:, or set config.#{key}.api_key, " \
                         "or set #{api_key_env}",
    }
    [key, settings]
  end

  azure_endpoint = "https://acme.openai.azure.com/openai/v1"
  azure = {
    provider_class: Riffer::Providers::Azure,
    label: "Azure",
    api_key_env: "AZURE_OPENAI_API_KEY",
    base_url: azure_endpoint,
    base_url_setting: :endpoint,
    required_config: { endpoint: azure_endpoint },
    missing_key_error: "Azure requires an API key and endpoint: pass api_key: and endpoint:, or set " \
                       "config.azure.api_key and config.azure.endpoint, or AZURE_OPENAI_API_KEY and " \
                       "AZURE_OPENAI_ENDPOINT",
  }

  { **shared_setup, azure: azure }.each do |key, settings|
    provider_class, label, api_key_env, base_url_setting =
      settings.values_at(:provider_class, :label, :api_key_env, :base_url_setting)
    api = apis.find { |base, _| provider_class < base }.last
    url = "#{settings[:base_url]}/#{api[:path]}"

    describe "#{key} provider" do
      let(:config) { Riffer.config.public_send(key) }
      let(:agent) { Class.new(Riffer::Agent) { model "#{key}/vendor-model" }.new }

      before do
        settings[:required_config].each { |name, value| config.public_send(:"#{name}=", value) }
      end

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

      it "sends requests to a configured #{base_url_setting}" do
        config.api_key = "config_key"
        config.public_send(:"#{base_url_setting}=", "https://eu.example.test")
        stub_api("https://eu.example.test/#{api[:path]}", api[:text])

        expect(agent.generate("Hi").content).must_equal "Hello"
      end

      it "uses constructor settings over configured ones" do
        config.api_key = "config_key"
        config.public_send(:"#{base_url_setting}=", "https://eu.example.test")
        config.client = Object.new
        stub_api("https://own.example.test/#{api[:path]}", api[:text], api_key: "own_key")
        provider = provider_class.new(api_key: "own_key", base_url_setting => "https://own.example.test")

        expect(provider.generate_text(prompt: "Hi", model: "vendor-model").content).must_equal "Hello"
      end

      it "uses a configured client" do
        config.client = Object.new

        expect(provider_class.new.send(:client)).must_be_same_as config.client
      end

      it "names its own settings when it has no API key, whatever other providers' keys are set" do
        with_env(api_key_env => nil, "OPENAI_API_KEY" => "openai_key", "ANTHROPIC_API_KEY" => "anthropic_key") do
          error = expect { agent.generate("Hi") }.must_raise Riffer::ArgumentError

          expect(error.message).must_equal settings[:missing_key_error]
        end
      end

      it "names the provider in API errors" do
        config.api_key = "config_key"
        stub_request(:post, url).to_return(status: 401, body: '{"error":{"message":"Invalid key"}}')
        error = expect { agent.generate("Hi") }.must_raise Riffer::APIError

        expect(error.message).must_equal "#{label} API error (401): Invalid key"
      end
    end
  end

  it "tags reasoning as the provider's own" do
    item = { type: "reasoning", id: "rs_1", summary: [], encrypted_content: "enc" }
    parts = examples[:example_responses].new.send(:build_reasoning_parts, item)

    expect(parts.map(&:format)).must_equal ["example_responses-v1"]
  end

  describe "a custom provider without a config_key" do
    let(:provider_class) do
      Class.new(Riffer::Providers::OpenAICompatible::ChatCompletionsAPI) do
        private

        def label = "Custom"

        def default_base_url = "https://llm.example.test/api"
      end
    end

    it "sends requests with the API key passed in" do
      stub = stub_request(:post, "https://llm.example.test/api/chat/completions").
        with(headers: { "authorization" => "Bearer own_key" }).
        to_return(status: 200, body: "{}")

      provider_class.new(api_key: "own_key").generate_text(prompt: "Hi", model: "vendor-model")

      assert_requested stub
    end

    it "names only api_key: when it has no API key" do
      error = expect { provider_class.new.send(:client) }.must_raise Riffer::ArgumentError

      expect(error.message).must_equal "Custom requires an API key: pass api_key:"
    end

    it "reads its API key from an environment variable it names" do
      provider_class.define_method(:api_key_env) { "CUSTOM_LLM_KEY" }

      with_env("CUSTOM_LLM_KEY" => "env_key") do
        expect(provider_class.new.send(:client)).must_be_instance_of Riffer::Providers::OpenAI::Client
      end
    end
  end

  %i[label default_base_url client_class].each do |hook|
    it "requires a provider without its own client to define ##{hook}" do
      error = expect { Class.new(Riffer::Providers::Base).new.send(hook) }.must_raise NotImplementedError

      expect(error.message).must_equal "Subclasses must implement #build_client, or ##{hook}"
    end
  end
end
