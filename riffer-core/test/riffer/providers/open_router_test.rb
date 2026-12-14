# frozen_string_literal: true

require "test_helper"
require "openai"

describe Riffer::Providers::OpenRouter do
  let(:api_key) { ENV.fetch("OPENROUTER_API_KEY", "test_api_key") }

  before do
    Riffer.config.openrouter.api_key = api_key
    Riffer.config.future.openrouter_http_client = true
  end

  after do
    Riffer.config.openrouter.api_key = nil
    Riffer.config.openrouter.client = nil
    Riffer.config.future.openrouter_http_client = false
  end

  def fake_client(response = nil, sse: "", requests: [])
    client = Object.new
    client.define_singleton_method(:post) do |_path, body|
      requests << body
      response
    end
    client.define_singleton_method(:post_stream) do |_path, body, &block|
      requests << body
      block.call(sse)
    end
    client
  end

  def sse_body(chunks)
    [*chunks.map { |chunk| "data: #{chunk.to_json}\n\n" }, "data: [DONE]\n\n"].join
  end

  def install_chunks(provider, chunks, requests: [])
    provider.instance_variable_set(:@client, fake_client(sse: sse_body(chunks), requests: requests))
  end

  describe ".semconv_provider_name" do
    it "returns the semconv well-known value" do
      expect(Riffer::Providers::OpenRouter.semconv_provider_name).must_equal "openrouter"
    end
  end

  describe "finish reasons" do
    let(:provider) { Riffer::Providers::OpenRouter.new }

    it "normalizes stop" do
      expect(provider.send(:build_finish_reason, "stop").reason).must_equal :stop
    end

    it "normalizes length" do
      expect(provider.send(:build_finish_reason, "length").reason).must_equal :length
    end

    it "normalizes tool_calls" do
      expect(provider.send(:build_finish_reason, "tool_calls").reason).must_equal :tool_calls
    end

    it "normalizes content_filter" do
      expect(provider.send(:build_finish_reason, "content_filter").reason).must_equal :content_filter
    end

    it "normalizes error" do
      expect(provider.send(:build_finish_reason, "error").reason).must_equal :error
    end

    it "normalizes unknown values to other and keeps the raw value" do
      finish_reason = provider.send(:build_finish_reason, "model_length")

      expect([finish_reason.reason, finish_reason.raw]).must_equal [:other, "model_length"]
    end

    it "prefers the upstream native finish reason as raw" do
      finish_reason = provider.send(:build_finish_reason, "tool_calls", native: "tool_use")

      expect([finish_reason.reason, finish_reason.raw]).must_equal [:tool_calls, "tool_use"]
    end

    it "falls back to the normalized value as raw without a native finish reason" do
      finish_reason = provider.send(:build_finish_reason, "stop", native: "")

      expect([finish_reason.reason, finish_reason.raw]).must_equal [:stop, "stop"]
    end

    it "reads native_finish_reason from the choice's raw data" do
      response = { choices: [{ finish_reason: "stop", native_finish_reason: "end_turn" }] }
      finish_reason = provider.send(:extract_finish_reason, response)

      expect([finish_reason.reason, finish_reason.raw]).must_equal [:stop, "end_turn"]
    end

    it "returns nil without a finish reason" do
      expect(provider.send(:build_finish_reason, nil)).must_be_nil
    end

    it "reads the model OpenRouter routed to from the response" do
      response = { model: "anthropic/claude-4.5-haiku-20251001" }

      expect(provider.send(:extract_model, response)).must_equal "anthropic/claude-4.5-haiku-20251001"
    end

    it "extracts the finish reason when generating" do
      VCR.use_cassette(
        "Riffer_Providers_OpenRouter/_generate_text/when_prompt_is_provided/returns_an_Assistant_message",
      ) do
        result = provider.generate_text(prompt: "Say hello", model: "anthropic/claude-haiku-4.5")

        expect(result.finish_reason).must_equal :stop
      end
    end

    it "emits a FinishReasonDone event when streaming" do
      VCR.use_cassette("Riffer_Providers_OpenRouter/_stream_text/when_prompt_is_provided/yields_stream_events") do
        events = provider.stream_text(prompt: "Say hello", model: "anthropic/claude-haiku-4.5").to_a
        done = events.find { |e| e.is_a?(Riffer::StreamEvents::FinishReasonDone) }

        expect(done.finish_reason).must_equal :stop
      end
    end
  end

  describe "#initialize" do
    it "creates the provider" do
      provider = Riffer::Providers::OpenRouter.new

      expect(provider).must_be_instance_of Riffer::Providers::OpenRouter
    end

    it "takes no arguments" do
      expect { Riffer::Providers::OpenRouter.new(api_key: api_key) }.must_raise ArgumentError
    end

    it "raises on unknown constructor options" do
      expect { Riffer::Providers::OpenRouter.new(timeout: 60) }.must_raise ArgumentError
    end
  end

  describe "client resolution" do
    it "builds an OpenRouter client from the configured api_key" do
      stub = stub_request(:post, "#{Riffer::Providers::OpenRouter::BASE_URL}/chat/completions").
        with(headers: { "authorization" => "Bearer #{api_key}" }).
        to_return(status: 200, body: "{}")
      client = Riffer::Providers::OpenRouter.new.send(:client)
      client.post("chat/completions", {})

      expect(client).must_be_instance_of Riffer::Providers::OpenAI::Client
      assert_requested stub
    end

    it "labels errors from the client it builds as OpenRouter" do
      body = '{"error":{"message":"No cookie auth credentials found","code":401}}'
      url = "#{Riffer::Providers::OpenRouter::BASE_URL}/chat/completions"
      stub_request(:post, url).to_return(status: 401, body: body)
      client = Riffer::Providers::OpenRouter.new.send(:client)
      error = expect { client.post("chat/completions", {}) }.must_raise Riffer::APIError

      expect(error.message).must_equal "OpenRouter API error (401): No cookie auth credentials found"
    end

    it "falls back to OPENROUTER_API_KEY" do
      Riffer.config.openrouter.api_key = nil

      with_env("OPENROUTER_API_KEY" => "env-key") do
        expect(Riffer::Providers::OpenRouter.new.send(:client)).must_be_instance_of Riffer::Providers::OpenAI::Client
      end
    end

    it "uses the configured client" do
      configured = Object.new
      Riffer.config.openrouter.client = configured

      expect(Riffer::Providers::OpenRouter.new.send(:client)).must_be_same_as configured
    end

    it "resolves a configured client Proc on every call" do
      calls = 0
      Riffer.config.openrouter.client = -> { calls += 1 }
      provider = Riffer::Providers::OpenRouter.new

      provider.send(:client)
      provider.send(:client)

      expect(calls).must_equal 2
    end

    it "memoizes the client it builds" do
      provider = Riffer::Providers::OpenRouter.new

      expect(provider.send(:client)).must_be_same_as provider.send(:client)
    end

    it "never falls back to OPENAI_API_KEY" do
      Riffer.config.openrouter.api_key = nil

      with_env("OPENAI_API_KEY" => "sk-openai-secret", "OPENROUTER_API_KEY" => nil) do
        error = expect { Riffer::Providers::OpenRouter.new.send(:client) }.must_raise Riffer::ArgumentError
        expect(error.message).must_include "OPENROUTER_API_KEY"
      end
    end

    it "rejects an openai gem client" do
      Riffer.config.openrouter.client = OpenAI::Client.new(api_key: "k", base_url: Riffer::Providers::OpenRouter::BASE_URL)

      error = expect { Riffer::Providers::OpenRouter.new.send(:client) }.must_raise Riffer::ArgumentError
      expect(error.message).must_include "config.future.openrouter_http_client"
    end

    describe "without config.future.openrouter_http_client" do
      before { Riffer.config.future.openrouter_http_client = false }

      it "reports the deprecation" do
        error = expect { Riffer::Providers::OpenRouter.new.send(:client) }.must_raise Riffer::DeprecationError
        expect(error.message).must_include "config.future.openrouter_http_client"
      end

      it "sends requests through the openai gem client it builds" do
        provider = Riffer::Providers::OpenRouter.new

        expect(allow_deprecations { provider.send(:client) }).must_be_instance_of Riffer::Providers::OpenRouter::GemTransport
        expect(provider.send(:build_client).api_key).must_equal api_key
      end

      it "wraps a configured openai gem client" do
        Riffer.config.openrouter.client = OpenAI::Client.new(api_key: "k", base_url: Riffer::Providers::OpenRouter::BASE_URL)

        transport = allow_deprecations { Riffer::Providers::OpenRouter.new.send(:client) }

        expect(transport).must_be_instance_of Riffer::Providers::OpenRouter::GemTransport
      end

      it "uses a configured riffer client with no warning" do
        configured = Riffer::Providers::OpenAI::Client.new(api_key: "k", base_url: Riffer::Providers::OpenRouter::BASE_URL)
        Riffer.config.openrouter.client = configured

        expect(Riffer::Providers::OpenRouter.new.send(:client)).must_be_same_as configured
      end

      # Borrowing the openai gem must never send an OpenAI credential to OpenRouter.
      it "never falls back to OPENAI_API_KEY" do
        Riffer.config.openrouter.api_key = nil

        with_env("OPENAI_API_KEY" => "sk-openai-secret", "OPENROUTER_API_KEY" => nil) do
          expect { Riffer::Providers::OpenRouter.new.send(:build_client) }.must_raise ArgumentError
        end
      end

      it "generates through the gem" do
        VCR.use_cassette(
          "Riffer_Providers_OpenRouter/_generate_text/when_prompt_is_provided/returns_an_Assistant_message",
        ) do
          provider = Riffer::Providers::OpenRouter.new
          result = allow_deprecations do
            provider.generate_text(prompt: "Say hello", model: "anthropic/claude-haiku-4.5")
          end

          expect([result.content.empty?, result.finish_reason]).must_equal [false, :stop]
        end
      end

      it "streams through the gem" do
        VCR.use_cassette("Riffer_Providers_OpenRouter/_stream_text/when_prompt_is_provided/yields_stream_events") do
          provider = Riffer::Providers::OpenRouter.new
          events = allow_deprecations do
            provider.stream_text(prompt: "Say hello", model: "anthropic/claude-haiku-4.5").to_a
          end

          expect(events.grep(Riffer::StreamEvents::TextDone)).wont_be_empty
          expect(events.grep(Riffer::StreamEvents::TokenUsageDone)).wont_be_empty
        end
      end

      it "raises the gem's APIStatusError for an error chunk sent mid-stream" do
        chunk = { id: "gen-1", object: "chat.completion.chunk", created: 1, model: "meta-llama/llama-4-scout" }
        events = [
          chunk.merge(choices: [{ index: 0, delta: { role: "assistant", content: "Hel" }, finish_reason: nil }]),
          chunk.merge(
            error: { code: "server_error", message: "Provider disconnected unexpectedly" },
            choices: [{ index: 0, delta: { content: "" }, finish_reason: "error" }],
          ),
        ]
        stub_request(:post, "#{Riffer::Providers::OpenRouter::BASE_URL}/chat/completions").
          to_return(status: 200, body: sse_body(events), headers: { "content-type" => "text/event-stream" })
        received = []

        error = expect do
          allow_deprecations do
            Riffer::Providers::OpenRouter.new.stream_text(prompt: "hi", model: "meta-llama/llama-4-scout").
              each { |event| received << event }
          end
        end.must_raise OpenAI::Errors::APIStatusError

        expect(error.message).must_equal "Provider disconnected unexpectedly"
        expect(received.map(&:class)).must_equal [Riffer::StreamEvents::TextDelta]
      end
    end
  end

  describe "#build_request_params" do
    let(:provider) { Riffer::Providers::OpenRouter.new }
    let(:user_message) { Riffer::Messages::User.new("Hello") }

    it "includes model and messages" do
      params = provider.send(:build_request_params, [user_message], "anthropic/claude-sonnet-4.6", {})

      expect(params[:model]).must_equal "anthropic/claude-sonnet-4.6"
      expect(params[:messages]).must_equal [{ role: "user", content: "Hello" }]
    end

    it "forwards arbitrary options to the request body" do
      params = provider.send(
        :build_request_params,
        [user_message],
        "openai/gpt-4o-mini",
        { temperature: 0.5, max_tokens: 100 },
      )

      expect(params[:temperature]).must_equal 0.5
      expect(params[:max_tokens]).must_equal 100
    end

    it "normalises string reasoning to {effort: ...} hash" do
      params = provider.send(:build_request_params, [user_message], "deepseek/deepseek-r1", { reasoning: "high" })

      expect(params[:reasoning]).must_equal({ effort: "high" })
    end

    it "passes hash reasoning through verbatim" do
      params = provider.send(
        :build_request_params,
        [user_message],
        "deepseek/deepseek-r1",
        { reasoning: { effort: "medium", max_tokens: 5000 } },
      )

      expect(params[:reasoning]).must_equal({ effort: "medium", max_tokens: 5000 })
    end

    it "does not set reasoning when option is nil" do
      params = provider.send(:build_request_params, [user_message], "openai/gpt-4o-mini", {})

      expect(params.key?(:reasoning)).must_equal false
    end

    it "passes OpenRouter `provider` option through verbatim" do
      provider_block = { order: ["anthropic"], allow_fallbacks: false }
      params = provider.send(
        :build_request_params,
        [user_message],
        "anthropic/claude-sonnet-4.6",
        { provider: provider_block },
      )

      expect(params[:provider]).must_equal provider_block
    end

    it "passes OpenRouter `models` fallback array through verbatim" do
      fallbacks = ["openai/gpt-4o", "anthropic/claude-sonnet-4.6"]
      params = provider.send(:build_request_params, [user_message], "openai/gpt-4o-mini", { models: fallbacks })

      expect(params[:models]).must_equal fallbacks
    end

    it "passes `transforms` array through verbatim" do
      params = provider.send(
        :build_request_params,
        [user_message],
        "openai/gpt-4o-mini",
        { transforms: ["middle-out"] },
      )

      expect(params[:transforms]).must_equal ["middle-out"]
    end

    it "does not leak structured_output kwarg to the request body" do
      params_obj = Riffer::Params.new
      params_obj.required(:sentiment, :string)
      structured_output = Riffer::Agent::StructuredOutput.new(params_obj)

      params = provider.send(
        :build_request_params,
        [user_message],
        "openai/gpt-4o-mini",
        { structured_output: structured_output },
      )

      expect(params.key?(:structured_output)).must_equal false
    end

    it "converts structured_output to response_format json_schema" do
      params_obj = Riffer::Params.new
      params_obj.required(:sentiment, :string)
      structured_output = Riffer::Agent::StructuredOutput.new(params_obj)

      params = provider.send(
        :build_request_params,
        [user_message],
        "openai/gpt-4o-mini",
        { structured_output: structured_output },
      )

      expect(params[:response_format][:type]).must_equal "json_schema"
      expect(params[:response_format][:json_schema][:strict]).must_equal true
    end

    it "does not include response_format when structured_output is omitted" do
      params = provider.send(:build_request_params, [user_message], "openai/gpt-4o-mini", {})

      expect(params.key?(:response_format)).must_equal false
    end
  end

  describe "tags" do
    let(:provider) { Riffer::Providers::OpenRouter.new }
    let(:messages) { [Riffer::Messages::User.new("Hello")] }

    # Tags arrive already normalized from Run, so these pass clean String maps.
    it "maps all tags to metadata" do
      params = provider.send(
        :build_request_params,
        messages,
        "openai/gpt-4o-mini",
        { tags: { "team" => "growth", "user_id" => "u_1" } },
      )

      expect(params[:metadata]).must_equal({ "team" => "growth", "user_id" => "u_1" })
    end

    it "merges tags over metadata set in model_options" do
      params = provider.send(
        :build_request_params,
        messages,
        "openai/gpt-4o-mini",
        { metadata: { "env" => "prod", "team" => "ops" }, tags: { "team" => "growth" } },
      )

      expect(params[:metadata]).must_equal({ "env" => "prod", "team" => "growth" })
    end

    it "maps the reserved user_id to the user field while keeping it in metadata" do
      params = provider.send(:build_request_params, messages, "openai/gpt-4o-mini", { tags: { "user_id" => "u_1" } })

      expect([params[:user], params[:metadata]]).must_equal(["u_1", { "user_id" => "u_1" }])
    end

    it "omits the user field when no user_id tag is present" do
      params = provider.send(:build_request_params, messages, "openai/gpt-4o-mini", { tags: { "team" => "growth" } })

      expect(params.key?(:user)).must_equal false
    end

    it "does not pass tags through to API params" do
      params = provider.send(:build_request_params, messages, "openai/gpt-4o-mini", { tags: { "team" => "growth" } })

      expect(params.key?(:tags)).must_equal false
    end
  end

  describe "per-call tags (end-to-end)" do
    let(:provider) { Riffer::Providers::OpenRouter.new }

    # VCR's :body matcher fails the test if tags stop reaching the wire.
    it "forwards per-call tags to the request" do
      VCR.use_cassette("Riffer_Providers_OpenRouter/tags/forwards_metadata_and_user") do
        result = provider.generate_text(
          prompt: "Say hello",
          model: "anthropic/claude-haiku-4.5",
          tags: { "user_id" => "u_1", "team" => "growth" },
        )

        expect(result).must_be_instance_of Riffer::Messages::Assistant
      end
    end
  end

  describe "tool conversion" do
    let(:provider) { Riffer::Providers::OpenRouter.new }

    let(:weather_tool) do
      stub_tool("GetWeather") do
        description "Get the current weather for a city"
        params do
          required :city, :string, description: "The city name"
        end
      end
    end

    it "wraps the tool definition in a function envelope" do
      params = provider.send(
        :build_request_params,
        [Riffer::Messages::User.new("hi")],
        "openai/gpt-4o-mini",
        { tools: [weather_tool] },
      )
      tool = params[:tools].first

      expect(tool[:type]).must_equal "function"
      expect(tool[:function][:name]).must_equal "get_weather"
      expect(tool[:function][:description]).must_equal "Get the current weather for a city"
    end

    it "applies strict schema to the tool parameters" do
      format = provider.send(:convert_tool_to_chat_completions_format, weather_tool)

      expect(format[:function][:strict]).must_equal true
      expect(format[:function][:parameters][:required]).must_include "city"
    end

    it "sends strict false for a tool whose schema isn't strict" do
      weather_tool.define_singleton_method(:strict_schema?) { false }

      format = provider.send(:convert_tool_to_chat_completions_format, weather_tool)

      expect(format[:function][:strict]).must_equal false
    end
  end

  describe "message conversion" do
    let(:provider) { Riffer::Providers::OpenRouter.new }

    it "maps System messages to role: system" do
      messages = [Riffer::Messages::System.new("Be concise"), Riffer::Messages::User.new("Hi")]
      result = provider.send(:convert_messages_to_chat_completions_format, messages)

      expect(result.first).must_equal({ role: "system", content: "Be concise" })
    end

    it "maps User messages with no files to role: user with string content" do
      result = provider.send(:convert_messages_to_chat_completions_format, [Riffer::Messages::User.new("Hi")])

      expect(result.first).must_equal({ role: "user", content: "Hi" })
    end

    it "maps User messages with image files to multi-part content" do
      file = Riffer::Messages::User::FilePart.new(data: "abc", media_type: "image/png")
      result = provider.send(
        :convert_messages_to_chat_completions_format,
        [Riffer::Messages::User.new("Look", files: [file])],
      )
      content = result.first[:content]

      expect(content.first).must_equal({ type: "text", text: "Look" })
      expect(content.last[:type]).must_equal "image_url"
      expect(content.last[:image_url][:url]).must_equal "data:image/png;base64,abc"
    end

    it "maps Assistant text-only messages to role: assistant with content" do
      result = provider.send(:convert_messages_to_chat_completions_format, [Riffer::Messages::Assistant.new("Hello!")])

      expect(result.first).must_equal({ role: "assistant", content: "Hello!" })
    end

    it "maps Assistant tool calls to the nested tool_calls array shape" do
      assistant = Riffer::Messages::Assistant.new(
        "",
        tool_calls: [
          Riffer::Messages::Assistant::ToolCall.new(
            call_id: "call_123",
            name: "get_weather",
            arguments: '{"city":"Toronto"}',
          ),
        ],
      )
      result = provider.send(:convert_messages_to_chat_completions_format, [assistant])
      assistant_msg = result.first

      expect(assistant_msg[:role]).must_equal "assistant"
      tc = assistant_msg[:tool_calls].first

      expect(tc[:id]).must_equal "call_123"
      expect(tc[:type]).must_equal "function"
      expect(tc[:function][:name]).must_equal "get_weather"
      expect(tc[:function][:arguments]).must_equal '{"city":"Toronto"}'
    end

    it "maps Tool messages to role: tool with tool_call_id" do
      tool_msg = Riffer::Messages::Tool.new("15 degrees", tool_call_id: "call_123", name: "get_weather")
      result = provider.send(:convert_messages_to_chat_completions_format, [tool_msg])

      expect(result.first).must_equal({ role: "tool", tool_call_id: "call_123", content: "15 degrees" })
    end
  end

  describe "file conversion" do
    let(:provider) { Riffer::Providers::OpenRouter.new }

    it "encodes base64 images as a data URL" do
      file = Riffer::Messages::User::FilePart.new(data: "xyz", media_type: "image/jpeg")
      result = provider.send(:convert_file_part_to_chat_completions_format, file)

      expect(result).must_equal({ type: "image_url", image_url: { url: "data:image/jpeg;base64,xyz" } })
    end

    it "passes through image URLs without re-encoding" do
      file = Riffer::Messages::User::FilePart.new(url: "https://example.com/cat.png", media_type: "image/png")
      result = provider.send(:convert_file_part_to_chat_completions_format, file)

      expect(result[:image_url][:url]).must_equal "https://example.com/cat.png"
    end

    it "encodes documents under the file content type" do
      file = Riffer::Messages::User::FilePart.new(data: "pdfdata", media_type: "application/pdf", filename: "doc.pdf")
      result = provider.send(:convert_file_part_to_chat_completions_format, file)

      expect(result[:type]).must_equal "file"
      expect(result[:file][:file_data]).must_equal "data:application/pdf;base64,pdfdata"
      expect(result[:file][:filename]).must_equal "doc.pdf"
    end

    it "names an unnamed document after its media type" do
      file = Riffer::Messages::User::FilePart.new(bytes: "a,b", media_type: "text/csv")
      result = provider.send(:convert_file_part_to_chat_completions_format, file)

      expect(result[:file][:filename]).must_equal "file.csv"
    end

    it "encodes a raw bytes image as a data URL" do
      file = Riffer::Messages::User::FilePart.new(bytes: "png-bytes", media_type: "image/png")
      result = provider.send(:convert_file_part_to_chat_completions_format, file)

      expect(result[:image_url][:url]).must_equal "data:image/png;base64,#{Base64.strict_encode64('png-bytes')}"
    end

    it "encodes inline data instead of the url for an image that has both" do
      file = Riffer::Messages::User::FilePart.new(data: "xyz", url: "https://example.com/cat.png",
                                                  media_type: "image/png",)
      result = provider.send(:convert_file_part_to_chat_completions_format, file)

      expect(result[:image_url][:url]).must_equal "data:image/png;base64,xyz"
    end

    it "encodes a raw bytes document as a data URL" do
      file = Riffer::Messages::User::FilePart.new(bytes: "pdf-bytes", media_type: "application/pdf")
      result = provider.send(:convert_file_part_to_chat_completions_format, file)

      expect(result[:file][:file_data]).must_equal "data:application/pdf;base64,#{Base64.strict_encode64('pdf-bytes')}"
    end
  end

  describe "extract_token_usage" do
    let(:provider) { Riffer::Providers::OpenRouter.new }

    it "maps Chat Completions prompt_tokens/completion_tokens to Riffer's input/output naming" do
      response = { usage: { prompt_tokens: 42, completion_tokens: 17, total_tokens: 59 } }

      result = provider.send(:extract_token_usage, response)

      expect(result.input_tokens).must_equal 42
      expect(result.output_tokens).must_equal 17
    end

    it "returns nil when usage is missing" do
      response = {}

      expect(provider.send(:extract_token_usage, response)).must_be_nil
    end
  end

  describe "#generate_text" do
    describe "when prompt is provided" do
      it "returns an Assistant message" do
        VCR.use_cassette(
          "Riffer_Providers_OpenRouter/_generate_text/when_prompt_is_provided/returns_an_Assistant_message",
        ) do
          provider = Riffer::Providers::OpenRouter.new
          result = provider.generate_text(prompt: "Say hello", model: "anthropic/claude-haiku-4.5")

          expect(result).must_be_instance_of Riffer::Messages::Assistant
        end
      end

      it "returns non-empty content" do
        VCR.use_cassette(
          "Riffer_Providers_OpenRouter/_generate_text/when_prompt_is_provided/returns_an_Assistant_message",
        ) do
          provider = Riffer::Providers::OpenRouter.new
          result = provider.generate_text(prompt: "Say hello", model: "anthropic/claude-haiku-4.5")

          expect(result.content).wont_be_empty
        end
      end
    end
  end

  describe "#stream_text" do
    describe "when prompt is provided" do
      it "returns an Enumerator" do
        VCR.use_cassette("Riffer_Providers_OpenRouter/_stream_text/when_prompt_is_provided/yields_stream_events") do
          provider = Riffer::Providers::OpenRouter.new
          result = provider.stream_text(prompt: "Say hello", model: "anthropic/claude-haiku-4.5")

          expect(result).must_be_instance_of Enumerator
        end
      end

      it "yields TextDelta events" do
        VCR.use_cassette("Riffer_Providers_OpenRouter/_stream_text/when_prompt_is_provided/yields_stream_events") do
          provider = Riffer::Providers::OpenRouter.new
          events = provider.stream_text(prompt: "Say hello", model: "anthropic/claude-haiku-4.5").to_a
          deltas = events.grep(Riffer::StreamEvents::TextDelta)

          expect(deltas).wont_be_empty
        end
      end

      it "yields TextDone event" do
        VCR.use_cassette("Riffer_Providers_OpenRouter/_stream_text/when_prompt_is_provided/yields_stream_events") do
          provider = Riffer::Providers::OpenRouter.new
          events = provider.stream_text(prompt: "Say hello", model: "anthropic/claude-haiku-4.5").to_a
          done = events.find { |e| e.is_a?(Riffer::StreamEvents::TextDone) }

          expect(done).wont_be_nil
        end
      end
    end

    describe "when messages are provided" do
      it "yields stream events" do
        VCR.use_cassette("Riffer_Providers_OpenRouter/_stream_text/when_messages_are_provided/yields_stream_events") do
          provider = Riffer::Providers::OpenRouter.new
          events = provider.stream_text(
            messages: [{ role: "user", content: "Say hello" }],
            model: "anthropic/claude-haiku-4.5",
          ).to_a

          expect(events).wont_be_empty
        end
      end
    end
  end

  describe "errors reported in a 200 response" do
    let(:provider) { Riffer::Providers::OpenRouter.new }
    let(:completions_url) { "#{Riffer::Providers::OpenRouter::BASE_URL}/chat/completions" }

    it "raises an APIError for a response carrying an error and no choices" do
      body = {
        error: { code: 400, message: "Provider returned error", metadata: { provider_name: "DeepInfra" } },
      }.to_json
      stub_request(:post, completions_url).
        to_return(status: 200, body: body, headers: { "content-type" => "application/json" })

      error = expect do
        provider.generate_text(prompt: "hi", model: "meta-llama/llama-4-scout")
      end.must_raise Riffer::APIError

      expect(error.message).must_equal "OpenRouter API error (400): Provider returned error"
      expect(JSON.parse(error.body, symbolize_names: true)[:error][:metadata]).must_equal(provider_name: "DeepInfra")
    end

    it "raises an APIError for an error chunk sent mid-stream" do
      chunk = { id: "gen-1", object: "chat.completion.chunk", created: 1, model: "meta-llama/llama-4-scout" }
      events = [
        chunk.merge(choices: [{ index: 0, delta: { role: "assistant", content: "Hel" }, finish_reason: nil }]),
        chunk.merge(
          error: { code: "server_error", message: "Provider disconnected unexpectedly" },
          choices: [{ index: 0, delta: { content: "" }, finish_reason: "error" }],
        ),
      ]
      stub_request(:post, completions_url).
        to_return(status: 200, body: sse_body(events), headers: { "content-type" => "text/event-stream" })
      received = []

      error = expect do
        provider.stream_text(prompt: "hi", model: "meta-llama/llama-4-scout").each { |event| received << event }
      end.must_raise Riffer::APIError

      expect(error.message).must_equal(
        "Chat Completions stream error (server_error): Provider disconnected unexpectedly",
      )
      expect(JSON.parse(error.body, symbolize_names: true)[:error][:code]).must_equal "server_error"
      expect(received.map(&:class)).must_equal [Riffer::StreamEvents::TextDelta]
    end
  end

  describe "structured output" do
    let(:basic_structured_output) do
      params = Riffer::Params.new
      params.required(:sentiment, :string)
      params.required(:score, :number)
      Riffer::Agent::StructuredOutput.new(params)
    end

    it "returns valid JSON content" do
      VCR.use_cassette("Riffer_Providers_OpenRouter/_generate_text/structured_output/returns_structured_json") do
        provider = Riffer::Providers::OpenRouter.new
        result = provider.generate_text(
          prompt: "Analyze the sentiment of: 'I love this product, it is amazing!'",
          model: "openai/gpt-4o-mini",
          structured_output: basic_structured_output,
        )
        JSON.parse(result.content)
      end
    end

    it "includes sentiment and score keys" do
      VCR.use_cassette("Riffer_Providers_OpenRouter/_generate_text/structured_output/returns_structured_json") do
        provider = Riffer::Providers::OpenRouter.new
        result = provider.generate_text(
          prompt: "Analyze the sentiment of: 'I love this product, it is amazing!'",
          model: "openai/gpt-4o-mini",
          structured_output: basic_structured_output,
        )
        parsed = JSON.parse(result.content)

        expect(parsed.key?("sentiment")).must_equal true
        expect(parsed.key?("score")).must_equal true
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
        VCR.use_cassette("Riffer_Providers_OpenRouter/tool_calling/_generate_text/returns_tool_calls") do
          provider = Riffer::Providers::OpenRouter.new
          result = provider.generate_text(
            prompt: "What is the weather in Toronto?",
            model: "anthropic/claude-haiku-4.5",
            tools: [weather_tool],
          )

          expect(result.tool_calls).wont_be_empty
        end
      end

      it "returns correct tool name" do
        VCR.use_cassette("Riffer_Providers_OpenRouter/tool_calling/_generate_text/returns_tool_calls") do
          provider = Riffer::Providers::OpenRouter.new
          result = provider.generate_text(
            prompt: "What is the weather in Toronto?",
            model: "anthropic/claude-haiku-4.5",
            tools: [weather_tool],
          )

          expect(result.tool_calls.first.name).must_equal "get_weather"
        end
      end

      it "reports the model OpenRouter routed to" do
        VCR.use_cassette("Riffer_Providers_OpenRouter/tool_calling/_generate_text/returns_tool_calls") do
          result = Riffer::Providers::OpenRouter.new.generate_text(
            prompt: "What is the weather in Toronto?",
            model: "anthropic/claude-haiku-4.5",
            tools: [weather_tool],
          )

          expect(result.model).must_equal "anthropic/claude-4.5-haiku-20251001"
        end
      end

      it "parses tool call arguments correctly" do
        VCR.use_cassette("Riffer_Providers_OpenRouter/tool_calling/_generate_text/returns_tool_calls") do
          provider = Riffer::Providers::OpenRouter.new
          result = provider.generate_text(
            prompt: "What is the weather in Toronto?",
            model: "anthropic/claude-haiku-4.5",
            tools: [weather_tool],
          )
          args = JSON.parse(result.tool_calls.first.arguments)

          expect(args["city"]).must_equal "Toronto"
        end
      end

      it "includes tool call id" do
        VCR.use_cassette("Riffer_Providers_OpenRouter/tool_calling/_generate_text/returns_tool_calls") do
          provider = Riffer::Providers::OpenRouter.new
          result = provider.generate_text(
            prompt: "What is the weather in Toronto?",
            model: "anthropic/claude-haiku-4.5",
            tools: [weather_tool],
          )

          expect(result.tool_calls.first.call_id).wont_be_nil
        end
      end
    end

    describe "#generate_text with Tool message in history" do
      it "returns Assistant message with content" do
        VCR.use_cassette("Riffer_Providers_OpenRouter/tool_calling/_generate_text/with_tool_message") do
          provider = Riffer::Providers::OpenRouter.new
          messages = [
            Riffer::Messages::User.new("What is the weather in Toronto?"),
            Riffer::Messages::Assistant.new(
              "",
              tool_calls: [
                Riffer::Messages::Assistant::ToolCall.new(
                  call_id: "call_abc",
                  name: "get_weather",
                  arguments: '{"city":"Toronto"}',
                ),
              ],
            ),
            Riffer::Messages::Tool.new(
              "The weather in Toronto is 15 degrees Celsius.",
              tool_call_id: "call_abc",
              name: "get_weather",
            ),
          ]
          result = provider.generate_text(
            messages: messages,
            model: "anthropic/claude-haiku-4.5",
            tools: [weather_tool],
          )

          expect(result.content).wont_be_empty
        end
      end
    end

    describe "#stream_text with tools" do
      it "yields ToolCallDone event with correct name and arguments" do
        VCR.use_cassette("Riffer_Providers_OpenRouter/tool_calling/_stream_text/yields_tool_call_done") do
          provider = Riffer::Providers::OpenRouter.new
          events = provider.stream_text(
            prompt: "What is the weather in Toronto?",
            model: "anthropic/claude-haiku-4.5",
            tools: [weather_tool],
          ).to_a
          tool_done = events.find { |e| e.is_a?(Riffer::StreamEvents::ToolCallDone) }

          expect(tool_done).wont_be_nil
          expect(tool_done.name).must_equal "get_weather"
          args = JSON.parse(tool_done.arguments)

          expect(args["city"]).must_equal "Toronto"
        end
      end

      it "yields the model OpenRouter routed to" do
        VCR.use_cassette("Riffer_Providers_OpenRouter/tool_calling/_stream_text/yields_tool_call_done") do
          events = Riffer::Providers::OpenRouter.new.stream_text(
            prompt: "What is the weather in Toronto?",
            model: "anthropic/claude-haiku-4.5",
            tools: [weather_tool],
          ).to_a

          expect(events.grep(Riffer::StreamEvents::FinishReasonDone).map(&:model)).
            must_equal ["anthropic/claude-4.5-haiku-20251001"]
        end
      end
    end
  end

  describe "file handling" do
    let(:image_base64) do
      "iVBORw0KGgoAAAANSUhEUgAAADIAAAAyCAIAAACRXR/mAAAAQ0lEQVR4nO3OMQ0AMAwDsPAnvRHonxyWDMB5yaD+QEtLS0tLa0N/" \
        "oKWlpaWltaE/0NLS0tLS2tAfaGlpaWlpbegPTh97K7rEaOcNTQAAAABJRU5ErkJggg=="
    end

    describe "#generate_text with image" do
      it "returns an Assistant message with content" do
        VCR.use_cassette("Riffer_Providers_OpenRouter/file_handling/_generate_text/with_image") do
          provider = Riffer::Providers::OpenRouter.new
          file = Riffer::Messages::User::FilePart.new(data: image_base64, media_type: "image/png")
          result = provider.generate_text(
            prompt: "Describe this image briefly",
            model: "openai/gpt-4o-mini",
            files: [file],
          )

          expect(result).must_be_instance_of Riffer::Messages::Assistant
          expect(result.content).wont_be_empty
        end
      end
    end
  end

  describe "reasoning" do
    describe "#stream_text with reasoning enabled" do
      it "yields ReasoningDelta events" do
        VCR.use_cassette("Riffer_Providers_OpenRouter/reasoning/_stream_text/yields_reasoning_delta") do
          provider = Riffer::Providers::OpenRouter.new
          events = provider.stream_text(
            prompt: "What is 7 times 8? Think step by step.",
            model: "deepseek/deepseek-r1",
            reasoning: "low",
          ).to_a
          reasoning_deltas = events.grep(Riffer::StreamEvents::ReasoningDelta)

          expect(reasoning_deltas).wont_be_empty
        end
      end

      it "yields ReasoningDone event" do
        VCR.use_cassette("Riffer_Providers_OpenRouter/reasoning/_stream_text/yields_reasoning_delta") do
          provider = Riffer::Providers::OpenRouter.new
          events = provider.stream_text(
            prompt: "What is 7 times 8? Think step by step.",
            model: "deepseek/deepseek-r1",
            reasoning: "low",
          ).to_a
          reasoning_done = events.find { |e| e.is_a?(Riffer::StreamEvents::ReasoningDone) }

          expect(reasoning_done).wont_be_nil
          expect(reasoning_done.part.type).must_equal :text
          expect(reasoning_done.part.text).wont_be_empty
          expect(reasoning_done.part.format).must_equal "unknown"
        end
      end
    end

    describe "#stream_text replaying reasoning on the next turn" do
      it "sends turn one's signed reasoning back and gets an answer" do
        VCR.use_cassette("Riffer_Providers_OpenRouter/reasoning/_stream_text/replays_reasoning_details") do
          provider = Riffer::Providers::OpenRouter.new
          options = { model: "anthropic/claude-haiku-4.5", reasoning: { max_tokens: 1024 }, max_tokens: 1200 }
          question = Riffer::Messages::User.new("What is 17 times 23? Reply with just the number.")

          first = provider.stream_text(messages: [question], **options).to_a
          parts = first.grep(Riffer::StreamEvents::ReasoningDone).map(&:part)
          answer = first.find { |e| e.is_a?(Riffer::StreamEvents::TextDone) }.content

          expect(parts).wont_be_empty
          expect(parts.map(&:format).uniq).must_equal ["anthropic-claude-v1"]
          expect(parts.first.signature).wont_be_nil

          history = [
            question,
            Riffer::Messages::Assistant.new(answer, reasoning: parts),
            Riffer::Messages::User.new("Now add 10. Reply with just the number."),
          ]
          second = provider.stream_text(messages: history, **options).to_a
          text_done = second.find { |e| e.is_a?(Riffer::StreamEvents::TextDone) }

          expect(text_done.content).must_include "401"
        end
      end
    end

    describe "#generate_text with reasoning enabled" do
      it "captures reasoning_details as reasoning parts" do
        VCR.use_cassette("Riffer_Providers_OpenRouter/reasoning/_generate_text/captures_reasoning_details") do
          provider = Riffer::Providers::OpenRouter.new
          result = provider.generate_text(
            prompt: "What is 17 times 23? Reply with just the number.",
            model: "openai/gpt-5-nano",
            reasoning: "low",
          )

          expect(result.reasoning).wont_be_empty
          expect(result.reasoning.map(&:format).uniq).must_equal ["openai-responses-v1"]
          expect(result.reasoning.map(&:type)).must_equal %i[summary encrypted]
        end
      end

      it "replays reasoning across a tool call round trip" do
        VCR.use_cassette("Riffer_Providers_OpenRouter/reasoning/_generate_text/replays_reasoning_with_tool_result") do
          weather_tool = stub_tool("GetWeather") do
            description "Get the current weather for a city"
            params do
              required :city, :string, description: "The city name"
            end
          end
          provider = Riffer::Providers::OpenRouter.new
          options = {
            model: "anthropic/claude-haiku-4.5",
            reasoning: { max_tokens: 1024 },
            max_tokens: 1200,
            tools: [weather_tool],
          }
          question = Riffer::Messages::User.new("What is the weather in Toronto?")

          first = provider.generate_text(messages: [question], **options)
          tool_call = first.tool_calls.first

          expect(first.reasoning).wont_be_empty
          expect(first.reasoning.first.signature).wont_be_nil
          expect(tool_call.name).must_equal "get_weather"

          history = [
            question,
            first,
            Riffer::Messages::Tool.new(
              "15 degrees Celsius and sunny.",
              tool_call_id: tool_call.call_id,
              name: tool_call.name,
            ),
          ]
          second = provider.generate_text(messages: history, **options)

          expect(second.content).must_include "15"
        end
      end
    end

    describe "capturing reasoning_details" do
      let(:provider) { Riffer::Providers::OpenRouter.new }

      def completion_with(details)
        { choices: [{ message: { content: "42", role: "assistant", reasoning_details: details } }] }
      end

      it "maps each detail type onto a part, keeping every field" do
        response = completion_with(
          [
            { type: "reasoning.summary", summary: "Sum", id: "rs_1", format: "openai-responses-v1", index: 0 },
            { type: "reasoning.encrypted", data: "b3BhcXVl", id: "rs_1", format: "openai-responses-v1", index: 1 },
            { type: "reasoning.text", text: "Think", signature: "sig", format: "anthropic-claude-v1", index: 2 },
          ],
        )

        expect(provider.send(:extract_reasoning, response).map(&:to_h)).must_equal [
          { type: :summary, text: "Sum", id: "rs_1", format: "openai-responses-v1" },
          { type: :encrypted, data: "b3BhcXVl", id: "rs_1", format: "openai-responses-v1" },
          { type: :text, text: "Think", signature: "sig", format: "anthropic-claude-v1" },
        ]
      end

      it "skips detail types it does not know" do
        response = completion_with([{ type: "reasoning.future", format: "unknown" }])

        expect(provider.send(:extract_reasoning, response)).must_equal []
      end

      it "returns no parts when the response carries no reasoning_details" do
        expect(provider.send(:extract_reasoning, completion_with(nil))).must_equal []
      end
    end

    describe "streaming reasoning_details" do
      let(:provider) { Riffer::Providers::OpenRouter.new }

      def stream_details(*fragments)
        chunks = fragments.map { |detail| { choices: [{ delta: { reasoning_details: [detail] } }] } }
        install_chunks(provider, chunks)
        provider.stream_text(prompt: "hi", model: "x/y").to_a
      end

      it "merges fragments sharing an index into one part" do
        events = stream_details(
          { type: "reasoning.text", text: "Let me ", format: "anthropic-claude-v1", index: 0 },
          { type: "reasoning.text", text: "think.", format: "anthropic-claude-v1", index: 0 },
          { type: "reasoning.text", text: "", signature: "sig", format: "anthropic-claude-v1", index: 0 },
        )

        expect(events.grep(Riffer::StreamEvents::ReasoningDelta).map(&:content)).must_equal ["Let me ", "think."]
        expect(events.grep(Riffer::StreamEvents::ReasoningDone).map { |e| e.part.to_h }).must_equal [
          { type: :text, text: "Let me think.", signature: "sig", format: "anthropic-claude-v1" },
        ]
      end

      it "emits one part per index in stream order" do
        events = stream_details(
          { type: "reasoning.summary", summary: "Sum", id: "rs_1", format: "openai-responses-v1", index: 0 },
          { type: "reasoning.encrypted", data: "b3Bh", id: "rs_1", format: "openai-responses-v1", index: 1 },
        )

        types = events.grep(Riffer::StreamEvents::ReasoningDone).map { |e| e.part.type }

        expect(types).must_equal %i[summary encrypted]
      end
    end

    describe "replaying reasoning" do
      let(:provider) { Riffer::Providers::OpenRouter.new }

      def part(**attributes)
        Riffer::Messages::Assistant::ReasoningPart.new(**attributes)
      end

      def convert(reasoning)
        assistant = Riffer::Messages::Assistant.new("42", reasoning: reasoning)
        provider.send(:convert_messages_to_chat_completions_format, [assistant]).first
      end

      it "sends recognized parts back as reasoning_details in their original order" do
        reasoning = [
          part(type: :summary, text: "Sum", id: "rs_1", format: "openai-responses-v1"),
          part(type: :encrypted, data: "b3Bh", id: "rs_1", format: "openai-responses-v1"),
          part(type: :text, text: "Think", signature: "sig", format: "anthropic-claude-v1"),
        ]

        expect(convert(reasoning)[:reasoning_details]).must_equal [
          { type: "reasoning.summary", summary: "Sum", id: "rs_1", format: "openai-responses-v1" },
          { type: "reasoning.encrypted", data: "b3Bh", id: "rs_1", format: "openai-responses-v1" },
          { type: "reasoning.text", text: "Think", signature: "sig", format: "anthropic-claude-v1" },
        ]
      end

      it "skips parts with no format or a format OpenRouter does not produce" do
        reasoning = [
          part(type: :text, text: "legacy"),
          part(type: :text, text: "mock", format: "mock-v1"),
          part(type: :text, text: "kept", format: "unknown"),
        ]

        expect(convert(reasoning)[:reasoning_details]).must_equal [
          { type: "reasoning.text", text: "kept", format: "unknown" },
        ]
      end

      it "omits reasoning_details when no part is replayable" do
        reasoning = [part(type: :text, text: "legacy")]

        expect(convert(reasoning).key?(:reasoning_details)).must_equal false
      end
    end
  end

  describe "reasoning level" do
    let(:provider) { Riffer::Providers::OpenRouter.new }

    it "maps :off to effort none" do
      expect(provider.send(:default_reasoning_options, :off)).must_equal({ reasoning: "none" })
    end

    it "passes every other level through as the effort" do
      %i[low medium high xhigh max].each do |level|
        expect(provider.send(:default_reasoning_options, level)).must_equal({ reasoning: level.to_s })
      end
    end
  end

  describe "usage" do
    describe "#generate_text" do
      it "includes token usage in the response" do
        VCR.use_cassette("Riffer_Providers_OpenRouter/usage/_generate_text/includes_usage") do
          provider = Riffer::Providers::OpenRouter.new
          result = provider.generate_text(prompt: "Say hello", model: "anthropic/claude-haiku-4.5")

          expect(result.token_usage).wont_be_nil
          expect(result.token_usage.input_tokens).must_be :>, 0
          expect(result.token_usage.output_tokens).must_be :>, 0
        end
      end
    end

    describe "#stream_text" do
      it "yields TokenUsageDone event" do
        VCR.use_cassette("Riffer_Providers_OpenRouter/usage/_stream_text/yields_usage_done") do
          provider = Riffer::Providers::OpenRouter.new
          events = provider.stream_text(prompt: "Say hello", model: "anthropic/claude-haiku-4.5").to_a
          usage_done = events.find { |e| e.is_a?(Riffer::StreamEvents::TokenUsageDone) }

          expect(usage_done).wont_be_nil
          expect(usage_done.token_usage.input_tokens).must_be :>, 0
          expect(usage_done.token_usage.output_tokens).must_be :>, 0
        end
      end
    end

    describe "cache read tokens" do
      it "surfaces cached_tokens from prompt_tokens_details" do
        provider = Riffer::Providers::OpenRouter.new
        response = {
          usage: { prompt_tokens: 580, completion_tokens: 54, total_tokens: 634,
                   prompt_tokens_details: { cached_tokens: 100 }, },
        }
        token_usage = provider.send(:extract_token_usage, response)

        expect(token_usage.cache_read_tokens).must_equal 100
      end

      it "leaves cache_read_tokens nil when details are absent" do
        provider = Riffer::Providers::OpenRouter.new
        response = { usage: { prompt_tokens: 580, completion_tokens: 54, total_tokens: 634 } }
        token_usage = provider.send(:extract_token_usage, response)

        expect(token_usage.cache_read_tokens).must_be_nil
      end
    end
  end

  describe "#stream_text tool-call edge cases" do
    let(:provider) { Riffer::Providers::OpenRouter.new }

    it "flushes accumulated tool calls when the stream ends with finish_reason other than tool_calls" do
      # Non-compliant upstreams can end a tool call with finish_reason: "stop".
      tc = { index: 0, id: "call_abc", function: { name: "get_weather", arguments: '{"city":"Toronto"}' } }
      tool_chunk = { choices: [{ delta: { tool_calls: [tc] } }] }
      stop_chunk = { choices: [{ finish_reason: "stop" }] }
      install_chunks(provider, [tool_chunk, stop_chunk])

      events = provider.stream_text(prompt: "weather?", model: "x/y").to_a
      done_events = events.grep(Riffer::StreamEvents::ToolCallDone)

      expect(done_events.size).must_equal 1
      expect(done_events.first.name).must_equal "get_weather"
      expect(done_events.first.arguments).must_equal '{"city":"Toronto"}'
      expect(done_events.first.call_id).must_equal "call_abc"
    end

    it "carries the upstream native finish reason as raw on FinishReasonDone" do
      chunk = { choices: [{ finish_reason: "stop", native_finish_reason: "end_turn" }] }
      install_chunks(provider, [chunk])

      done = provider.stream_text(prompt: "hi", model: "x/y").to_a.find { |e| e.is_a?(Riffer::StreamEvents::FinishReasonDone) }

      expect([done.finish_reason, done.raw_finish_reason]).must_equal [:stop, "end_turn"]
    end

    it "assigns distinct fallback ids when multiple tool calls arrive without ids" do
      tc0 = { index: 0, function: { name: "tool_a", arguments: "{}" } }
      tc1 = { index: 1, function: { name: "tool_b", arguments: "{}" } }
      chunk = { choices: [{ delta: { tool_calls: [tc0, tc1] }, finish_reason: "tool_calls" }] }
      install_chunks(provider, [chunk])

      events = provider.stream_text(prompt: "do things", model: "x/y").to_a
      done_events = events.grep(Riffer::StreamEvents::ToolCallDone)
      item_ids = done_events.map(&:item_id)
      call_ids = done_events.map(&:call_id)

      expect(item_ids).must_equal %w[tool_0 tool_1]
      expect(call_ids).must_equal %w[tool_0 tool_1]
    end
  end

  describe "stream_options merging" do
    it "preserves caller-supplied stream_options while still opting into usage" do
      provider = Riffer::Providers::OpenRouter.new

      requests = []
      install_chunks(provider, [], requests: requests)

      provider.stream_text(
        prompt: "hi",
        model: "x/y",
        stream_options: { include_obfuscation: false },
      ).to_a

      expect(requests.first[:stream_options]).must_equal(include_obfuscation: false, include_usage: true)
      expect(requests.first[:stream]).must_equal true
    end
  end

  describe "deferred tools" do
    let(:provider) { Riffer::Providers::OpenRouter.new }
    let(:gateway_tool) { Riffer::Providers::DeferredToolGateway::Tool }
    let(:gateway_wire_name) { "riffer_gateway" }
    let(:loader) { stub_tool("ConnectCalendar") { description "Connects the calendar" } }
    let(:list_events) do
      stub_tool("ListEvents") do
        identifier "calendar/list_events"
        description "Lists calendar events"
        params { required :date, :string }
      end
    end

    let(:gateway_arguments) { '{"name":"calendar/list_events","arguments":"{\"date\":\"2026-11-06\"}"}' }
    let(:list_events_call) do
      Riffer::Messages::Assistant::ToolCall.new(
        call_id: "call_2",
        name: "calendar/list_events",
        arguments: '{"date":"2026-11-06"}',
      )
    end

    def install_completion(provider, requests)
      tool_call = { id: "call_2", type: "function",
                    function: { name: gateway_wire_name, arguments: gateway_arguments }, }
      completion = {
        choices: [{ message: { role: "assistant", content: nil, tool_calls: [tool_call] },
                    finish_reason: "tool_calls", }],
      }
      provider.instance_variable_set(:@client, fake_client(completion, requests: requests))
    end

    def generate(provider, **options)
      provider.generate_text(
        model: "openai/gpt-5-mini",
        tools: [loader],
        deferred_tools: [list_events],
        riffer_deferred_tools_strategy: :gateway,
        **options,
      )
    end

    it "raises for native deferred tools, pointing at the gateway strategy" do
      requests = []
      install_completion(provider, requests)

      err = expect do
        provider.generate_text(prompt: "What's on?", model: "openai/gpt-5-mini", deferred_tools: [list_events])
      end.must_raise Riffer::ArgumentError
      expect(err.message).must_match(/use deferred_tools\(\.\.\., strategy: :gateway\)/)
      expect(requests).must_be_empty
    end

    it "raises for native deferred tools when streaming" do
      expect do
        provider.stream_text(prompt: "What's on?", model: "openai/gpt-5-mini", deferred_tools: [list_events])
      end.must_raise Riffer::ArgumentError
    end

    it "sends the gateway as a strict tool and returns its call as a call to the real tool" do
      requests = []
      install_completion(provider, requests)

      message = generate(provider, prompt: "What's on?")

      expect(requests.first[:tools].last).must_equal(
        type: "function",
        function: {
          name: gateway_wire_name,
          description: gateway_tool.description,
          parameters: gateway_tool.parameters_schema(strict: true),
          strict: true,
        },
      )
      expect(requests.first.key?(:deferred_tools)).must_equal false
      expect(message.tool_calls).must_equal [list_events_call]
    end

    it "replays tool arguments that aren't a JSON object as {}" do
      params = provider.send(:build_request_params, malformed_tool_call_history, "openai/gpt-5.4-mini", {})

      arguments = params[:messages][1][:tool_calls].map { |call| call[:function][:arguments] }

      expect(arguments).must_equal ["{}", "{}", '{"day":"mon"}', "{}"]
    end

    it "sends a call to a loaded tool back through the gateway" do
      requests = []
      install_completion(provider, requests)
      load_call = Riffer::Messages::Assistant::ToolCall.new(call_id: "call_1", name: "connect_calendar",
                                                            arguments: "{}",)
      messages = [
        Riffer::Messages::User.new("What's on?"),
        Riffer::Messages::Assistant.new("", tool_calls: [load_call]),
        Riffer::Messages::Tool.new(
          "",
          tool_call_id: "call_1",
          name: "connect_calendar",
          loaded_tools: [Riffer::Messages::Tool::LoadedTool.from_tool(list_events)],
        ),
        Riffer::Messages::Assistant.new("", tool_calls: [list_events_call]),
        Riffer::Messages::Tool.new("3 events", tool_call_id: "call_2", name: "calendar/list_events"),
      ]

      generate(provider, messages: messages)

      expect(requests.first[:messages].drop(3)).must_equal [
        {
          role: "assistant",
          tool_calls: [
            { id: "call_2", type: "function", function: { name: gateway_wire_name, arguments: gateway_arguments } },
          ],
        },
        { role: "tool", tool_call_id: "call_2", content: "3 events" },
      ]
    end
  end
end
