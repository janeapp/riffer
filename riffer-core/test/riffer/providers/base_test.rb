# frozen_string_literal: true

require "test_helper"
require "json"
require "tmpdir"

class BaseTestNamedProvider < Riffer::Providers::Base
end

class ChatTracingExplodingProvider < Riffer::Providers::Mock
  private

  def execute_generate(_params, request:)
    raise Riffer::Error, "generate boom"
  end

  def execute_stream(_params, yielder, request:)
    yielder << Riffer::StreamEvents::TextDelta.new("partial")
    raise Riffer::Error, "stream boom"
  end
end

class ChatTracingSilentStreamProvider < Riffer::Providers::Mock
  private

  def execute_stream(params, yielder, request:); end
end

class NoDefaultReasoningProvider < Riffer::Providers::Mock
  private

  def default_reasoning_options(_level)
    nil
  end
end

class DefaultReasoningProvider < Riffer::Providers::Mock
  private

  def default_reasoning_options(level)
    { reasoning: { effort: level.to_s, source: "default" } }
  end
end

class RawFinishReasonProvider < Riffer::Providers::Mock
  private

  def extract_finish_reason(_response, request:)
    Riffer::Providers::FinishReason.new(reason: :length, raw: "max_tokens")
  end
end

class NoSuperProvider < Riffer::Providers::Base
  def initialize; end # rubocop:disable Lint/MissingSuper

  private

  def build_client
    :built
  end
end

class ProviderMetadataProvider < Riffer::Providers::Mock
  private

  def build_request_params(request)
    super.merge(upstream: "us-east-1")
  end

  def extract_provider_metadata(_response, params, request:)
    { "upstream" => params.fetch(:upstream) }
  end
end

describe Riffer::Providers::Base do
  let(:provider) { Riffer::Providers::Base.new }

  describe ".skills_adapter" do
    it "returns MarkdownAdapter by default" do
      expect(Riffer::Providers::Base.skills_adapter).must_equal Riffer::Skills::MarkdownAdapter
    end

    it "ignores the model argument" do
      expect(Riffer::Providers::Base.skills_adapter("anything/at-all")).must_equal Riffer::Skills::MarkdownAdapter
    end
  end

  describe ".semconv_provider_name" do
    it "derives the snake_cased class name by default" do
      expect(BaseTestNamedProvider.semconv_provider_name).must_equal "base_test_named_provider"
    end

    it "falls back to unknown for anonymous classes" do
      expect(Class.new(Riffer::Providers::Base).semconv_provider_name).must_equal "unknown"
    end
  end

  describe "#inspect" do
    it "keeps constructor credentials out" do
      expect(Riffer::Providers::OpenAI.new(api_key: "sk-secret").inspect).wont_include "sk-secret"
    end
  end

  describe "client resolution" do
    it "calls a client Proc passed in on every request" do
      calls = 0
      provider = Riffer::Providers::Base.new(client: -> { calls += 1 })

      2.times { provider.send(:client) }

      expect(calls).must_equal 2
    end

    it "builds a client for a provider whose initialize does not call super" do
      expect(NoSuperProvider.new.send(:client)).must_equal :built
    end

    it "uses a client passed in" do
      expect(Riffer::Providers::Base.new(client: :given).send(:client)).must_equal :given
    end
  end

  describe "catalog argument" do
    let(:catalog) do
      Riffer::Catalog.new(
        models: {
          "mock/riffer-1" => {
            pricing: Riffer::Catalog::Rates.new(input: 1.0, output: 2.0),
            reasoning: { high: { effort: "from_catalog" } },
          },
        },
        aliases: {},
      )
    end

    it "prices usage from the catalog passed in" do
      provider = Riffer::Providers::Mock.new(catalog: catalog)
      usage = Riffer::Providers::TokenUsage.new(input_tokens: 1_000_000, output_tokens: 1_000_000)
      provider.stub_response("Hi", token_usage: usage)

      expect(provider.generate_text(prompt: "Hello", model: "riffer-1").token_usage.cost).must_equal 3.0
    end

    it "maps reasoning levels from the catalog passed in" do
      provider = Riffer::Providers::Mock.new(catalog: catalog)
      provider.generate_text(prompt: "Hello", model: "riffer-1", riffer_reasoning_level: :high)

      expect(provider.calls.last[:effort]).must_equal "from_catalog"
    end
  end

  describe "request passed to the hooks" do
    let(:lookup) { stub_tool("Lookup") { description "Looks things up" } }
    let(:deferred) { stub_tool("ListEvents") { description "Lists events" } }
    let(:requests) { [] }
    let(:provider) do
      recorded = requests
      Riffer::Providers::Mock.new.tap do |mock|
        mock.define_singleton_method(:build_request_params) { |request| super(request.tap { recorded << request }) }
      end
    end

    it "carries the messages, model and options" do
      provider.generate_text(
        prompt: "Hi", model: "riffer-1", tools: [lookup], deferred_tools: [deferred], temperature: 0.5,
      )
      request = requests.first

      expect(request.messages.map(&:content)).must_equal ["Hi"]
      expect(request.model).must_equal "riffer-1"
      expect(request.options).must_equal({ tools: [lookup], deferred_tools: [deferred], temperature: 0.5 })
    end

    it "can't be changed" do
      provider.generate_text(prompt: "Hi", model: "riffer-1", tools: [lookup])
      request = requests.first

      expect([request, *request.to_h.values_at(:messages, :options)].map(&:frozen?)).must_equal [true] * 3
    end

    it "keeps its tools when the caller changes the lists before reading the stream" do
      tools = [lookup]
      deferred_tools = [deferred]
      stream = provider.stream_text(prompt: "Hi", model: "riffer-1", tools: tools, deferred_tools: deferred_tools)
      [tools, deferred_tools].each(&:clear)
      stream.to_a

      expect(requests.first.options.slice(:tools, :deferred_tools)).
        must_equal({ tools: [lookup], deferred_tools: [deferred] })
    end
  end

  describe "sharing one instance" do
    let(:list_tool) { stub_tool("ListEvents") { identifier "calendar/list" } }
    let(:client) do
      Object.new.tap do |client|
        client.define_singleton_method(:post_stream) do |_path, _body, &block|
          call = { index: 0, id: "c_1", function: { name: "calendar__list", arguments: "{}" } }
          chunk = {
            choices: [{ index: 0, delta: { tool_calls: [call] }, finish_reason: "tool_calls" }],
            usage: { prompt_tokens: 1_000_000, completion_tokens: 0 },
          }
          block.call("data: #{chunk.to_json}\n\n")
        end
      end
    end
    let(:provider) do
      models = { "openrouter/cheap" => 1.0, "openrouter/dear" => 5.0 }.transform_values do |input|
        { pricing: Riffer::Catalog::Rates.new(input: input, output: 0.0) }
      end
      Riffer::Providers::OpenRouter.new(client: client, catalog: Riffer::Catalog.new(models: models, aliases: {}))
    end

    it "decodes and prices each stream from its own request when they overlap" do
      streams = [
        provider.stream_text(prompt: "Hi", model: "cheap", tools: [list_tool]),
        provider.stream_text(prompt: "Hi", model: "dear"),
      ]
      results = streams.map do |stream|
        events = stream.to_a
        [
          events.grep(Riffer::StreamEvents::ToolCallDone).first.name,
          events.grep(Riffer::StreamEvents::TokenUsageDone).first.token_usage.cost,
        ]
      end

      expect(results).must_equal [["calendar/list", 1.0], ["calendar__list", 5.0]]
    end

    it "keeps nothing from a request on the instance" do
      before = provider.instance_variables
      provider.stream_text(prompt: "Hi", model: "cheap", tools: [list_tool]).to_a

      expect(provider.instance_variables).must_equal before
    end
  end

  describe "#generate_text finish reason" do
    let(:provider) { RawFinishReasonProvider.new }

    it "sets the normalized finish_reason on the message" do
      result = provider.generate_text(prompt: "Hello", model: "riffer-1")

      expect(result.finish_reason).must_equal :length
    end

    it "sets finish_reason_raw on the message" do
      result = provider.generate_text(prompt: "Hello", model: "riffer-1")

      expect(result.finish_reason_raw).must_equal "max_tokens"
    end

    it "leaves finish_reason_raw nil when the provider reports no raw value" do
      result = Riffer::Providers::Mock.new.generate_text(prompt: "Hello", model: "riffer-1")

      expect(result.finish_reason_raw).must_be_nil
    end
  end

  describe "#generate_text provider metadata" do
    it "puts the extract_provider_metadata result, read from the request params, on the message" do
      result = ProviderMetadataProvider.new.generate_text(prompt: "Hello", model: "riffer-1")

      expect(result.provider_metadata).must_equal({ "upstream" => "us-east-1" })
    end

    it "leaves provider_metadata empty when the provider doesn't override the hook" do
      result = Riffer::Providers::Mock.new.generate_text(prompt: "Hello", model: "riffer-1")

      expect(result.provider_metadata).must_equal({})
    end

    it "emits a ProviderMetadataDone from yield_provider_metadata" do
      events = []

      Riffer::Providers::Mock.new.send(:yield_provider_metadata, events, { "upstream" => "us-east-1" })

      expect(events.map(&:to_h)).must_equal [{ role: :assistant, provider_metadata: { "upstream" => "us-east-1" } }]
    end

    it "emits nothing from yield_provider_metadata for an empty hash" do
      events = []

      Riffer::Providers::Mock.new.send(:yield_provider_metadata, events, {})

      expect(events).must_equal []
    end

    it "keeps provider_metadata through merging consecutive assistant messages" do
      provider = Riffer::Providers::Mock.new
      messages = [
        Riffer::Messages::User.new("Hi"),
        Riffer::Messages::Assistant.new("One", provider_metadata: { "upstream" => "us-east-1" }),
        Riffer::Messages::Assistant.new("Two"),
      ]

      merged = provider.send(:merge_consecutive_messages, messages)

      expect(merged.last.provider_metadata).must_equal({ "upstream" => "us-east-1" })
    end
  end

  describe "response model" do
    let(:provider) { Riffer::Providers::Mock.new }

    it "sets the reported model on the generated message" do
      provider.stub_response("Hi", model: "riffer-1-2026-03-17")

      expect(provider.generate_text(prompt: "Hello", model: "riffer-1").model).must_equal "riffer-1-2026-03-17"
    end

    it "falls back to the requested model when the provider reports none" do
      expect(provider.generate_text(prompt: "Hello", model: "riffer-1").model).must_equal "riffer-1"
    end

    it "streams the reported model on FinishReasonDone" do
      provider.stub_response("Hi", model: "riffer-1-2026-03-17")
      events = provider.stream_text(prompt: "Hello", model: "riffer-1").to_a

      expect(events.grep(Riffer::StreamEvents::FinishReasonDone).map(&:model)).must_equal ["riffer-1-2026-03-17"]
    end

    it "streams no model on FinishReasonDone when the provider reports none" do
      events = provider.stream_text(prompt: "Hello", model: "riffer-1").to_a

      expect(events.grep(Riffer::StreamEvents::FinishReasonDone).map(&:model)).must_equal [nil]
    end
  end

  describe "#generate_text" do
    it "raises NotImplementedError when hook methods not implemented" do
      error = expect { provider.generate_text(prompt: "Hello") }.must_raise(NotImplementedError)
      expect(error.message).must_equal "Subclasses must implement #build_request_params"
    end

    it "raises ArgumentError when no prompt or messages provided" do
      error = expect { provider.generate_text }.must_raise(Riffer::ArgumentError)
      expect(error.message).must_equal "prompt is required when messages is not provided"
    end

    it "raises ArgumentError when both prompt and messages provided" do
      error = expect do
        provider.generate_text(prompt: "Hello", messages: [{ role: "user", content: "Hi" }])
      end.must_raise(Riffer::ArgumentError)
      expect(error.message).must_equal "cannot provide both prompt and messages"
    end

    it "raises ArgumentError when both system and messages provided" do
      error = expect do
        provider.generate_text(system: "You are helpful", messages: [{ role: "user", content: "Hi" }])
      end.must_raise(Riffer::ArgumentError)
      expect(error.message).must_equal "cannot provide both system and messages"
    end

    it "raises ArgumentError when messages has no user message" do
      error = expect do
        provider.generate_text(messages: [{ role: "system", content: "You are helpful" }])
      end.must_raise(Riffer::ArgumentError)
      expect(error.message).must_equal "messages must include at least one user message"
    end
  end

  describe "#stream_text" do
    it "raises NotImplementedError when hook methods not implemented" do
      error = expect { provider.stream_text(prompt: "Hello") }.must_raise(NotImplementedError)
      expect(error.message).must_equal "Subclasses must implement #build_request_params"
    end
  end

  describe "deferred_tools option" do
    let(:tool) { stub_tool("DeferredOptionTool") { description "Deferred" } }

    let(:provider) { Riffer::Providers::Mock.new }

    it "reaches the request params with the native strategy" do
      provider.generate_text(prompt: "Hello", model: "riffer-1", deferred_tools: [tool])

      expect(provider.calls.last[:deferred_tools]).must_equal [tool]
    end

    it "reaches the streamed request params with the native strategy" do
      provider.stream_text(prompt: "Hello", model: "riffer-1", deferred_tools: [tool]).each { |_| }

      expect(provider.calls.last[:deferred_tools]).must_equal [tool]
    end

    def gateway_options
      { prompt: "Hello", model: "riffer-1", deferred_tools: [tool], riffer_deferred_tools_strategy: :gateway }
    end

    it "is kept out of the request params with the gateway strategy" do
      provider.generate_text(**gateway_options)

      refute_includes provider.calls.last.keys, :deferred_tools
    end

    it "is kept out of the streamed request params with the gateway strategy" do
      provider.stream_text(**gateway_options).each { |_| }

      refute_includes provider.calls.last.keys, :deferred_tools
    end
  end

  describe "deferred tools gateway" do
    let(:provider) { Riffer::Providers::Mock.new }
    let(:gateway_name) { Riffer::Providers::DeferredToolGateway::Tool.name }
    let(:gateway_tool) { Riffer::Providers::DeferredToolGateway::Tool }
    let(:loader) { stub_tool("ConnectCalendar") { description "Connects the calendar" } }
    let(:list_events) do
      stub_tool("ListEvents") do
        identifier "calendar/list_events"
        description "Lists calendar events"
      end
    end

    let(:gateway_arguments) { '{"name":"calendar/list_events","arguments":"{\"day\":1}"}' }
    let(:question) { Riffer::Messages::User.new("What's on?") }
    let(:gateway_call) { { name: gateway_name, arguments: gateway_arguments, call_id: "c_3" } }

    def call(name, id, arguments = "{}")
      Riffer::Messages::Assistant::ToolCall.new(call_id: id, name: name, arguments: arguments)
    end

    def result(id, name, content, loaded: [])
      loaded_tools = loaded.map { |tool| Riffer::Messages::Tool::LoadedTool.from_tool(tool) }
      Riffer::Messages::Tool.new(content, tool_call_id: id, name: name, loaded_tools: loaded_tools)
    end

    def loaded_history
      [
        question,
        Riffer::Messages::Assistant.new("", tool_calls: [call("connect_calendar", "c_1")]),
        result("c_1", "connect_calendar", "", loaded: [list_events]),
        Riffer::Messages::Assistant.new("", tool_calls: [call("calendar/list_events", "c_2", '{"day":1}')]),
        result("c_2", "calendar/list_events", "3 events"),
      ]
    end

    def request_options
      { model: "riffer-1", tools: [loader], deferred_tools: [list_events], riffer_deferred_tools_strategy: :gateway }
    end

    def generate(messages)
      provider.generate_text(messages: messages, **request_options)
    end

    it "adds the gateway to the tools, the same before and after a load" do
      generate([question])
      generate(loaded_history)

      expect(provider.calls.map { |c| c[:tools] }).must_equal [[loader, gateway_tool], [loader, gateway_tool]]
    end

    it "sends the history with deferred calls wrapped and the loaded tools described" do
      generate(loaded_history)
      sent = provider.calls.last[:messages]

      expect(sent[2][:content]).must_match(%r{\AThese tools are now loaded\..*"name":"calendar/list_events"}m)
      expect(sent[3][:parts].first.slice(:name, :arguments)).
        must_equal({ name: gateway_name, arguments: gateway_arguments })
      expect(sent[4].slice(:tool_call_id, :name, :content)).
        must_equal({ tool_call_id: "c_2", name: gateway_name, content: "3 events" })
    end

    it "sends the history and the tools the same after the loaded tool stops being deferred" do
      create_event = stub_tool("CreateEvent") { description "Creates a calendar event" }
      generate(loaded_history)
      [[create_event], []].each do |deferred|
        provider.generate_text(messages: loaded_history, **request_options, deferred_tools: deferred)
      end

      sent = provider.calls.map { |c| c.slice(:messages, :tools) }

      expect(sent.drop(1)).must_equal [sent.first, sent.first]
    end

    it "keeps a call made while the tool was one of the agent's own as a direct call" do
      direct = [
        Riffer::Messages::Assistant.new("", tool_calls: [call("calendar/list_events", "c_0", '{"day":0}')]),
        result("c_0", "calendar/list_events", "2 events"),
      ]
      generate([question, *direct, *loaded_history.drop(1)])

      expect(provider.calls.last[:messages][1, 2]).must_equal direct.map(&:to_h)
    end

    it "sends no gateway when the agent defers nothing and the history hasn't gone through it" do
      provider.generate_text(messages: [question], **request_options, deferred_tools: [])

      expect(provider.calls.last[:tools]).must_equal [loader]
    end

    it "leaves the caller's messages as they were" do
      history = loaded_history
      before = history.map(&:to_h)
      generate(history)

      expect(history.map(&:to_h)).must_equal before
    end

    it "returns a gateway call as a call to the real tool" do
      provider.stub_response("", tool_calls: [gateway_call])

      expect(generate([question]).tool_calls).must_equal [call("calendar/list_events", "c_3", '{"day":1}')]
    end

    it "streams a gateway call as the real tool's ToolCallDone and none of its deltas" do
      provider.stub_response("", tool_calls: [gateway_call])
      events = provider.stream_text(messages: [question], **request_options).to_a

      expect(events.grep(Riffer::StreamEvents::ToolCallDelta)).must_be_empty
      expect(events.grep(Riffer::StreamEvents::ToolCallDone).map { |e| [e.call_id, e.name, e.arguments] }).
        must_equal [["c_3", "calendar/list_events", '{"day":1}']]
    end

    describe "when the model calls a deferred tool directly" do
      before do
        provider.stub_response("", tool_calls: [{ name: "calendar__list_events", arguments: "{}", call_id: "c_3" }])
      end

      it "returns the call under the tool's real name" do
        expect(generate([question]).tool_calls).must_equal [call("calendar/list_events", "c_3")]
      end

      it "streams the call's deltas and ToolCallDone under the tool's real name" do
        events = provider.stream_text(messages: [question], **request_options).to_a
        named = events.grep(Riffer::StreamEvents::ToolCallDelta) + events.grep(Riffer::StreamEvents::ToolCallDone)

        expect(named.map { |event| [event.class, event.name] }).must_equal [
          [Riffer::StreamEvents::ToolCallDelta, "calendar/list_events"],
          [Riffer::StreamEvents::ToolCallDone, "calendar/list_events"],
        ]
      end

      it "keeps the call on one of the agent's own tools with the same wire name" do
        provider.stub_response("", tool_calls: [{ name: "calendar__list_events", arguments: "{}", call_id: "c_4" }])
        own_tool = stub_tool("OwnListEvents") { identifier "calendar__list_events" }
        options = { **request_options, tools: [own_tool] }
        message = provider.generate_text(messages: [question], **options)
        events = provider.stream_text(messages: [question], **options).to_a
        named = events.grep(Riffer::StreamEvents::ToolCallDelta) + events.grep(Riffer::StreamEvents::ToolCallDone)

        expect([*message.tool_calls, *named].map(&:name)).must_equal ["calendar__list_events"] * 3
      end
    end

    it "keeps the strategy out of the request params" do
      generate([question])

      refute_includes provider.calls.last.keys, :riffer_deferred_tools_strategy
    end

    it "sends neither the gateway nor wrapped history with the native strategy" do
      provider.generate_text(messages: loaded_history, **request_options, riffer_deferred_tools_strategy: :native)

      expect(provider.calls.last[:tools]).must_equal [loader]
      expect(provider.calls.last[:deferred_tools]).must_equal [list_events]
      expect(provider.calls.last[:messages]).must_equal loaded_history.map(&:to_h)
    end

    it "sends no gateway without deferred tools" do
      provider.generate_text(prompt: "Hi", model: "riffer-1", tools: [loader])

      expect(provider.calls.last[:tools]).must_equal [loader]
    end

    describe "tracing" do
      before do
        skip "opentelemetry is not bundled" unless OTEL_SDK_AVAILABLE
        Riffer.config.tracing.enabled = true
        Riffer.config.tracing.capture_messages = true
        @exporter = install_in_memory_tracer_provider
      end

      after do
        Riffer.config.tracing.capture_messages = false
        Riffer.config.tracing.backend = nil
      end

      def captured(attribute)
        span = @exporter.finished_spans.find { |s| s.name.start_with?("chat") }
        parts = JSON.parse(span.attributes[attribute]).flat_map { |message| message["parts"] }
        parts.select { |part| part["type"] == "tool_call" }.map { |part| part["name"] }
      end

      it "records the history and a generated call under the real tool's name" do
        provider.stub_response("", tool_calls: [gateway_call])
        generate(loaded_history)

        expect(captured("gen_ai.input.messages")).must_equal %w[connect_calendar calendar/list_events]
        expect(captured("gen_ai.output.messages")).must_equal ["calendar/list_events"]
      end

      it "records a streamed call under the real tool's name" do
        provider.stub_response("", tool_calls: [gateway_call])
        provider.stream_text(messages: [question], **request_options).each { |_| }

        expect(captured("gen_ai.output.messages")).must_equal ["calendar/list_events"]
      end
    end
  end

  describe "prompted structured output" do
    let(:provider) { Riffer::Providers::Mock.new }
    let(:structured_output) do
      params = Riffer::Params.new
      params.required(:sentiment, :string)
      Riffer::Agent::StructuredOutput.new(params, strategy: :prompted)
    end

    let(:instructions) { structured_output.prompt_instructions }

    it "appends the schema to the user message instead of the native field" do
      provider.stub_response('{"sentiment":"positive"}')
      provider.generate_text(prompt: "Analyze", structured_output: structured_output)

      call = provider.calls.last

      expect(call.key?(:structured_output)).must_equal false
      expect(call[:messages]).must_equal [{ role: :user, content: "Analyze\n\n#{instructions}" }]
    end

    it "leaves the system prompt untouched" do
      provider.stub_response('{"sentiment":"positive"}')
      provider.generate_text(system: "Be terse.", prompt: "Analyze", structured_output: structured_output)

      expect(provider.calls.last[:messages].first).must_equal({ role: :system, content: "Be terse." })
    end

    it "appends the schema once to every user message, after merging consecutive ones" do
      provider.stub_response('{"sentiment":"positive"}')
      messages = [
        Riffer::Messages::User.new("First"),
        Riffer::Messages::User.new("Second"),
        Riffer::Messages::Assistant.new("Noted."),
        Riffer::Messages::User.new("Third"),
      ]
      provider.generate_text(messages: messages, structured_output: structured_output)

      expect(provider.calls.last[:messages]).must_equal [
        { role: :user, content: "First\n\nSecond\n\n#{instructions}" },
        { role: :assistant, parts: [{ part: :text, text: "Noted." }] },
        { role: :user, content: "Third\n\n#{instructions}" },
      ]
    end

    it "keeps the user message's id and files" do
      provider.stub_response('{"sentiment":"positive"}')
      file = Riffer::Messages::User::FilePart.new(media_type: "image/png", data: "YQ==")
      message = Riffer::Messages::User.new("Analyze", id: "msg-1", files: [file])
      provider.generate_text(messages: [message], structured_output: structured_output)

      expect(provider.calls.last[:messages].first.slice(:id, :files)).must_equal({ id: "msg-1", files: [file.to_h] })
    end

    it "does not modify the caller's messages" do
      provider.stub_response('{"sentiment":"positive"}')
      message = Riffer::Messages::User.new("Analyze")
      provider.generate_text(messages: [message], structured_output: structured_output)

      expect(message.content).must_equal "Analyze"
    end

    it "parses the reply onto the message" do
      provider.stub_response('{"sentiment":"positive"}')
      result = provider.generate_text(prompt: "Analyze", structured_output: structured_output)

      expect(result.structured_output).must_equal({ sentiment: "positive" })
    end

    it "appends the schema to the user message when streaming" do
      provider.stub_response('{"sentiment":"positive"}')
      provider.stream_text(prompt: "Analyze", structured_output: structured_output).to_a

      call = provider.calls.last

      expect(call.key?(:structured_output)).must_equal false
      expect(call[:messages]).must_equal [{ role: :user, content: "Analyze\n\n#{instructions}" }]
    end

    it "leaves messages alone under the native strategy" do
      native = Riffer::Agent::StructuredOutput.new(structured_output.params)
      provider.stub_response('{"sentiment":"positive"}')
      provider.generate_text(system: "Be terse.", prompt: "Analyze", structured_output: native)

      call = provider.calls.last

      expect(call[:structured_output]).must_equal native
      expect(call[:messages].map { |m| m[:content] }).must_equal ["Be terse.", "Analyze"]
    end
  end

  describe "file attachments" do
    let(:provider) { Riffer::Providers::Mock.new }
    let(:url_file) { Riffer::Messages::User::FilePart.from_url("https://example.com/file.pdf") }

    def deliver_as(delivery)
      provider.define_singleton_method(:file_delivery) { |_file| delivery }
    end

    %i[base64 bytes].each do |delivery|
      it "raises Riffer::FileDataMissingError for a #{delivery} file with no data, without downloading" do
        deliver_as(delivery)

        expect { provider.generate_text(prompt: "Hello", files: [url_file]) }.must_raise(Riffer::FileDataMissingError)
        expect { provider.stream_text(prompt: "Hello", files: [url_file]) }.must_raise(Riffer::FileDataMissingError)
        assert_not_requested :get, "https://example.com/file.pdf"
      end
    end

    it "sends a bytes file that already holds its data" do
      deliver_as(:bytes)
      url_file.cache_data_bytes("pdf")
      provider.generate_text(prompt: "Hello", files: [url_file])

      expect(provider.calls.last[:messages].first[:files]).must_equal [url_file.to_h]
    end

    it "passes a url file through" do
      provider.generate_text(prompt: "Hello", files: [url_file])

      expect(provider.calls.last[:messages].first[:files]).must_equal [url_file.to_h]
    end

    it "doesn't check a sha256" do
      deliver_as(:bytes)
      file = Riffer::Messages::User::FilePart.new(bytes: "inline", media_type: "text/plain",
                                                  sha256: Digest::SHA256.hexdigest("something else"),)
      provider.generate_text(prompt: "Hello", files: [file])

      expect(provider.calls.length).must_equal 1
    end

    it "raises Riffer::FileUnsupportedError for a provider without file support" do
      deliver_as(:unsupported)

      expect { provider.generate_text(prompt: "Hello", files: [url_file]) }.must_raise(Riffer::FileUnsupportedError)
    end

    it "raises Riffer::ArgumentError for an unknown file_delivery result" do
      deliver_as(:carrier_pigeon)

      expect { provider.generate_text(prompt: "Hello", files: [url_file]) }.must_raise(Riffer::ArgumentError)
    end

    describe "a file loaded without its content" do
      let(:loaded) { Riffer::Messages::User::FilePart.from_hash({ media_type: "application/pdf", filename: "a.pdf" }) }

      %i[url base64 bytes].each do |delivery|
        it "raises Riffer::FileDataMissingError for #{delivery} delivery, without sending" do
          deliver_as(delivery)

          expect { provider.generate_text(prompt: "Hello", files: [loaded]) }.must_raise(Riffer::FileDataMissingError)
          expect { provider.stream_text(prompt: "Hello", files: [loaded]) }.must_raise(Riffer::FileDataMissingError)
          expect(provider.calls).must_be_empty
        end
      end
    end
  end

  describe "#normalize_messages" do
    it "converts prompt to User message" do
      result = provider.send(:normalize_messages, prompt: "Hello", system: nil, messages: nil)

      expect(result.all?(Riffer::Messages::Base)).must_equal true
    end

    it "converts system and prompt to System and User messages" do
      result = provider.send(:normalize_messages, prompt: "Hello", system: "Be helpful", messages: nil)

      expect(result.all?(Riffer::Messages::Base)).must_equal true
    end

    describe "with message objects" do
      let(:messages) do
        [
          Riffer::Messages::User.new("Hello"),
          Riffer::Messages::Assistant.new("Hi there"),
        ]
      end

      it "preserves message objects when provided" do
        result = provider.send(:normalize_messages, prompt: nil, system: nil, messages: messages)

        expect(result).must_equal messages
      end
    end
  end

  describe "#merge_consecutive_messages" do
    it "passes through alternating messages unchanged" do
      messages = [
        Riffer::Messages::User.new("Hello"),
        Riffer::Messages::Assistant.new("Hi"),
        Riffer::Messages::User.new("How are you?"),
      ]

      result = provider.send(:merge_consecutive_messages, messages)

      expect(result.size).must_equal 3
    end

    it "passes through a single message unchanged" do
      messages = [Riffer::Messages::User.new("Hello")]

      result = provider.send(:merge_consecutive_messages, messages)

      expect(result.size).must_equal 1
      expect(result.first.content).must_equal "Hello"
    end

    it "merges consecutive user messages" do
      messages = [
        Riffer::Messages::User.new("First"),
        Riffer::Messages::User.new("Second"),
      ]

      result = provider.send(:merge_consecutive_messages, messages)

      expect(result.size).must_equal 1
      expect(result.first).must_be_instance_of Riffer::Messages::User
      expect(result.first.content).must_equal "First\n\nSecond"
    end

    it "merges subclasses whose constructor needs more than the role class's" do
      klasses = [Riffer::Messages::System, Riffer::Messages::User, Riffer::Messages::Assistant].map do |role_class|
        Class.new(role_class) do
          def initialize(content, source:)
            super(content)
            @source = source
          end
        end
      end

      klasses.each do |klass|
        messages = [klass.new("First", source: "app"), klass.superclass.new("Second")]

        result = provider.send(:merge_consecutive_messages, messages)

        expect(result.map(&:class)).must_equal [klass.superclass]
        expect(result.first.content).must_equal "First\n\nSecond"
      end
    end

    it "combines files when merging consecutive user messages" do
      file_a = Riffer::Messages::User::FilePart.new(data: "abc", media_type: "image/png")
      file_b = Riffer::Messages::User::FilePart.new(data: "def", media_type: "image/jpeg")
      messages = [
        Riffer::Messages::User.new("With image", files: [file_a]),
        Riffer::Messages::User.new("Another image", files: [file_b]),
      ]

      result = provider.send(:merge_consecutive_messages, messages)

      expect(result.size).must_equal 1
      expect(result.first.files).must_equal [file_a, file_b]
    end

    it "merges consecutive system messages" do
      messages = [
        Riffer::Messages::System.new("Rule one"),
        Riffer::Messages::System.new("Rule two"),
      ]

      result = provider.send(:merge_consecutive_messages, messages)

      expect(result.size).must_equal 1
      expect(result.first).must_be_instance_of Riffer::Messages::System
      expect(result.first.content).must_equal "Rule one\n\nRule two"
    end

    it "merges consecutive assistant messages and combines tool calls" do
      tc = Riffer::Messages::Assistant::ToolCall.new(call_id: "1", name: "foo", arguments: "{}")
      messages = [
        Riffer::Messages::Assistant.new("Part one", tool_calls: [tc]),
        Riffer::Messages::Assistant.new("Part two"),
      ]

      result = provider.send(:merge_consecutive_messages, messages)

      expect(result.size).must_equal 1
      expect(result.first).must_be_instance_of Riffer::Messages::Assistant
      expect(result.first.content).must_equal "Part one\n\nPart two"
      expect(result.first.tool_calls).must_equal [tc]
    end

    it "does not merge consecutive tool messages" do
      messages = [
        Riffer::Messages::Tool.new("Result A", tool_call_id: "1", name: "foo"),
        Riffer::Messages::Tool.new("Result B", tool_call_id: "2", name: "bar"),
      ]

      result = provider.send(:merge_consecutive_messages, messages)

      expect(result.size).must_equal 2
    end

    it "only merges consecutive runs in a mixed sequence" do
      messages = [
        Riffer::Messages::System.new("System"),
        Riffer::Messages::User.new("Context"),
        Riffer::Messages::User.new("Question"),
        Riffer::Messages::Assistant.new("Answer"),
        Riffer::Messages::Tool.new("Result", tool_call_id: "1", name: "t"),
        Riffer::Messages::Tool.new("Result 2", tool_call_id: "2", name: "t2"),
      ]

      result = provider.send(:merge_consecutive_messages, messages)

      expect(result.size).must_equal 5
      expect(result[0]).must_be_instance_of Riffer::Messages::System
      expect(result[1]).must_be_instance_of Riffer::Messages::User
      expect(result[1].content).must_equal "Context\n\nQuestion"
      expect(result[2]).must_be_instance_of Riffer::Messages::Assistant
      expect(result[3]).must_be_instance_of Riffer::Messages::Tool
      expect(result[4]).must_be_instance_of Riffer::Messages::Tool
    end

    it "merges context message with user message" do
      messages = [
        Riffer::Messages::System.new("You are helpful"),
        Riffer::Messages::User.new("Here is some context about the project"),
        Riffer::Messages::User.new("What does this code do?"),
      ]

      result = provider.send(:merge_consecutive_messages, messages)

      expect(result.size).must_equal 2
      expect(result[0]).must_be_instance_of Riffer::Messages::System
      expect(result[1]).must_be_instance_of Riffer::Messages::User
      expect(result[1].content).must_equal "Here is some context about the project\n\nWhat does this code do?"
    end
  end

  describe "tracing" do
    before do
      skip "opentelemetry is not bundled" unless OTEL_SDK_AVAILABLE
      Riffer.config.tracing.enabled = true
      @exporter = install_in_memory_tracer_provider
    end

    after do
      Riffer.config.tracing.enabled = true
      Riffer.config.tracing.capture_messages = false
      Riffer.config.tracing.backend = nil
    end

    let(:provider) { Riffer::Providers::Mock.new }

    let(:agent_class) do
      stub_agent do
        identifier "chat-traced-agent"
        model "mock/riffer-1"
      end
    end

    def chat_span
      @exporter.finished_spans.find { |span| span.name.start_with?("chat") }
    end

    it "names the span chat with the model" do
      provider.generate_text(prompt: "Hello", model: "riffer-1")

      expect(chat_span.name).must_equal "chat riffer-1"
    end

    it "names the span chat when no model is given" do
      provider.generate_text(prompt: "Hello")

      expect(chat_span.name).must_equal "chat"
    end

    it "marks the generate_text span as a client span" do
      provider.generate_text(prompt: "Hello", model: "riffer-1")

      expect(chat_span.kind).must_equal :client
    end

    it "stamps the reasoning level" do
      provider.generate_text(prompt: "Hello", model: "riffer-1", riffer_reasoning_level: :low)

      expect(chat_span.attributes["riffer.request.reasoning_level"]).must_equal "low"
    end

    it "sets the request attributes" do
      provider.generate_text(prompt: "Hello", model: "riffer-1")
      attributes = chat_span.attributes.slice("gen_ai.operation.name", "gen_ai.provider.name", "gen_ai.request.model")

      expect(attributes).must_equal(
        {
          "gen_ai.operation.name" => "chat",
          "gen_ai.provider.name" => "mock",
          "gen_ai.request.model" => "riffer-1",
        },
      )
    end

    it "records token usage when reported" do
      provider.stub_response(
        "Hi!",
        token_usage: Riffer::Providers::TokenUsage.new(
          input_tokens: 100,
          output_tokens: 50,
          cache_read_tokens: 30,
        ),
      )
      provider.generate_text(prompt: "Hello", model: "riffer-1")
      usage = chat_span.attributes.slice(
        "gen_ai.usage.input_tokens",
        "gen_ai.usage.output_tokens",
        "gen_ai.usage.cache_read.input_tokens",
      )

      expect(usage).must_equal(
        {
          "gen_ai.usage.input_tokens" => 100,
          "gen_ai.usage.output_tokens" => 50,
          "gen_ai.usage.cache_read.input_tokens" => 30,
        },
      )
    end

    it "omits usage attributes when not reported" do
      provider.generate_text(prompt: "Hello", model: "riffer-1")

      expect(chat_span.attributes).wont_include "gen_ai.usage.input_tokens"
    end

    it "stamps the cost when the call carries one" do
      provider.stub_response(
        "Hi!",
        token_usage: Riffer::Providers::TokenUsage.new(
          input_tokens: 100,
          output_tokens: 50,
          cost: 0.0021,
        ),
      )
      provider.generate_text(prompt: "Hello", model: "riffer-1")

      expect(chat_span.attributes["riffer.cost"]).must_equal 0.0021
    end

    it "records the normalized finish reason" do
      provider.generate_text(prompt: "Hello", model: "riffer-1")

      expect(chat_span.attributes["gen_ai.response.finish_reasons"]).must_equal ["stop"]
    end

    it "records tool_calls as the finish reason when tool calls are present" do
      provider.stub_response("", tool_calls: [{ name: "my_tool", arguments: "{}" }])
      provider.generate_text(prompt: "Hello", model: "riffer-1")

      expect(chat_span.attributes["gen_ai.response.finish_reasons"]).must_equal ["tool_calls"]
    end

    it "records the reported response model" do
      provider.stub_response("Hi!", model: "riffer-1-2026-03-17")
      provider.generate_text(prompt: "Hello", model: "riffer-1")

      expect(chat_span.attributes["gen_ai.response.model"]).must_equal "riffer-1-2026-03-17"
    end

    it "records the requested model as the response model when the provider reports none" do
      provider.generate_text(prompt: "Hello", model: "riffer-1")

      expect(chat_span.attributes["gen_ai.response.model"]).must_equal "riffer-1"
    end

    it "omits the raw finish reason when the provider reports none" do
      provider.generate_text(prompt: "Hello", model: "riffer-1")

      expect(chat_span.attributes).wont_include "riffer.finish_reason.raw"
    end

    it "stamps whitelisted request params" do
      provider.generate_text(prompt: "Hello", model: "riffer-1", temperature: 0.5, max_output_tokens: 128)
      params = chat_span.attributes.slice("gen_ai.request.temperature", "gen_ai.request.max_tokens")

      expect(params).must_equal({ "gen_ai.request.temperature" => 0.5, "gen_ai.request.max_tokens" => 128 })
    end

    it "keeps unknown options off the span" do
      provider.generate_text(prompt: "Hello", model: "riffer-1", custom_option: "secret")

      expect(chat_span.attributes.keys.grep(/custom_option/)).must_be_empty
    end

    it "keeps message content off the span by default" do
      provider.generate_text(prompt: "Hello", model: "riffer-1")

      expect(chat_span.attributes).wont_include "gen_ai.input.messages"
    end

    it "stamps error.type when the provider raises" do
      exploding = ChatTracingExplodingProvider.new

      expect { exploding.generate_text(prompt: "Hello", model: "riffer-1") }.must_raise(Riffer::Error)
      expect(chat_span.attributes["error.type"]).must_equal "Riffer::Error"
    end

    it "marks the span status as error when the provider raises" do
      exploding = ChatTracingExplodingProvider.new

      expect { exploding.generate_text(prompt: "Hello", model: "riffer-1") }.must_raise(Riffer::Error)
      expect(chat_span.status.code).must_equal OpenTelemetry::Trace::Status::ERROR
    end

    describe "#generate_text content capture" do
      before { Riffer.config.tracing.capture_messages = true }

      it "captures input messages as semconv JSON" do
        provider.generate_text(prompt: "Hi", model: "riffer-1")
        messages = JSON.parse(chat_span.attributes["gen_ai.input.messages"])

        expect(messages).must_equal [{ "role" => "user", "parts" => [{ "type" => "text", "content" => "Hi" }] }]
      end

      it "captures system instructions separately from input messages" do
        provider.generate_text(system: "Be brief", prompt: "Hi", model: "riffer-1")
        instructions = JSON.parse(chat_span.attributes["gen_ai.system_instructions"])

        expect(instructions).must_equal [{ "type" => "text", "content" => "Be brief" }]
      end

      it "captures the output message with its finish reason" do
        provider.stub_response("Hello!")
        provider.generate_text(prompt: "Hi", model: "riffer-1")
        output = JSON.parse(chat_span.attributes["gen_ai.output.messages"])

        expect(output).must_equal [{ "role" => "assistant", "parts" => [{ "type" => "text", "content" => "Hello!" }],
                                     "finish_reason" => "stop", }]
      end
    end

    it "emits no span before the enumerator is consumed" do
      provider.stream_text(prompt: "Hello", model: "riffer-1")

      expect(@exporter.finished_spans).must_be_empty
    end

    it "emits the chat span when the stream drains" do
      provider.stream_text(prompt: "Hello", model: "riffer-1").each { |_| }

      expect(chat_span.name).must_equal "chat riffer-1"
    end

    it "marks the stream_text span as a client span" do
      provider.stream_text(prompt: "Hello", model: "riffer-1").each { |_| }

      expect(chat_span.kind).must_equal :client
    end

    it "records token usage from the stream" do
      provider.stub_response(
        "Hi!",
        token_usage: Riffer::Providers::TokenUsage.new(input_tokens: 100, output_tokens: 50),
      )
      provider.stream_text(prompt: "Hello", model: "riffer-1").each { |_| }
      usage = chat_span.attributes.slice("gen_ai.usage.input_tokens", "gen_ai.usage.output_tokens")

      expect(usage).must_equal({ "gen_ai.usage.input_tokens" => 100, "gen_ai.usage.output_tokens" => 50 })
    end

    it "stamps the cost from the stream" do
      provider.stub_response(
        "Hi!",
        token_usage: Riffer::Providers::TokenUsage.new(
          input_tokens: 100,
          output_tokens: 50,
          cost: 0.0021,
        ),
      )
      provider.stream_text(prompt: "Hello", model: "riffer-1").each { |_| }

      expect(chat_span.attributes["riffer.cost"]).must_equal 0.0021
    end

    it "records the finish reason from the stream" do
      provider.stream_text(prompt: "Hello", model: "riffer-1").each { |_| }

      expect(chat_span.attributes["gen_ai.response.finish_reasons"]).must_equal ["stop"]
    end

    it "records the response model from the stream" do
      provider.stub_response("Hi!", model: "riffer-1-2026-03-17")
      provider.stream_text(prompt: "Hello", model: "riffer-1").each { |_| }

      expect(chat_span.attributes["gen_ai.response.model"]).must_equal "riffer-1-2026-03-17"
    end

    it "records the requested model as the response model when the stream reports none" do
      silent = ChatTracingSilentStreamProvider.new
      silent.stream_text(prompt: "Hello", model: "riffer-1").each { |_| }

      expect(chat_span.attributes["gen_ai.response.model"]).must_equal "riffer-1"
    end

    it "stamps the time to first chunk on the streamed span" do
      provider.stream_text(prompt: "Hello", model: "riffer-1").each { |_| }

      expect(chat_span.attributes["gen_ai.response.time_to_first_chunk"]).must_be :>, 0
    end

    it "omits the time to first chunk when the stream yields no events" do
      silent = ChatTracingSilentStreamProvider.new
      silent.stream_text(prompt: "Hello", model: "riffer-1").each { |_| }

      expect(chat_span.attributes).wont_include "gen_ai.response.time_to_first_chunk"
    end

    it "keeps the time to first chunk off the generate_text span" do
      provider.generate_text(prompt: "Hello", model: "riffer-1")

      expect(chat_span.attributes).wont_include "gen_ai.response.time_to_first_chunk"
    end

    it "parents the chat span to the trace active at the call" do
      enumerator = nil
      Riffer::Tracing.in_span("host") { enumerator = provider.stream_text(prompt: "Hello", model: "riffer-1") }
      enumerator.each { |_| }
      host = @exporter.finished_spans.find { |span| span.name == "host" }

      expect(chat_span.parent_span_id).must_equal host.span_id
    end

    it "captures streamed output when capture is on" do
      Riffer.config.tracing.capture_messages = true
      provider.stub_response("Hello there.")
      provider.stream_text(prompt: "Hi", model: "riffer-1").each { |_| }
      output = JSON.parse(chat_span.attributes["gen_ai.output.messages"])

      expect(output.dig(0, "parts", 0)).must_equal({ "type" => "text", "content" => "Hello there." })
    end

    it "stamps error.type when the stream raises mid-flight" do
      exploding = ChatTracingExplodingProvider.new

      expect { exploding.stream_text(prompt: "Hello", model: "riffer-1").each { |_| } }.must_raise(Riffer::Error)
      expect(chat_span.attributes["error.type"]).must_equal "Riffer::Error"
    end

    it "nests the chat span under the run span" do
      agent_class.new.generate("Hello")
      run_span = @exporter.finished_spans.find { |span| span.name.start_with?("invoke_agent") }

      expect(chat_span.parent_span_id).must_equal run_span.span_id
    end

    it "nests the streamed chat span under the run span" do
      agent_class.new.stream("Hello").each { |_| }
      run_span = @exporter.finished_spans.find { |span| span.name.start_with?("invoke_agent") }

      expect(chat_span.parent_span_id).must_equal run_span.span_id
    end

    it "emits no spans" do
      Riffer.config.tracing.enabled = false
      provider.generate_text(prompt: "Hello", model: "riffer-1")

      expect(@exporter.finished_spans).must_be_empty
    end
  end

  describe "reasoning" do
    before do
      reset_riffer_config!
      @dir = Dir.mktmpdir
      Riffer::Providers::Repository.register(:no_default_reasoning) { NoDefaultReasoningProvider }
      Riffer::Providers::Repository.register(:default_reasoning) { DefaultReasoningProvider }
    end

    after do
      reset_riffer_config!
      FileUtils.remove_entry(@dir)
      Riffer::Providers::Repository.unregister(:no_default_reasoning)
      Riffer::Providers::Repository.unregister(:default_reasoning)
    end

    let(:default_fragment) { { reasoning: { effort: "high", source: "default" } } }

    def use_catalog(models)
      path = File.join(@dir, "models.json")
      File.write(path, JSON.generate({ version: 1, models: models }))
      Riffer.configure { |config| config.catalog_files = [path] }
    end

    def sent_options(provider, model: "riffer-1", **options)
      provider.generate_text(prompt: "Hello", model: model, **options)
      provider.calls.last.except(:messages, :model)
    end

    it "uses the provider default when the catalog has no entry" do
      expect(sent_options(DefaultReasoningProvider.new, riffer_reasoning_level: :high)).must_equal default_fragment
    end

    it "prefers the catalog fragment over the provider default" do
      fragment = { "reasoning" => { "budget" => 24_576 } }
      use_catalog({ "default_reasoning/riffer-1" => { "reasoning" => { "high" => fragment } } })

      expect(sent_options(DefaultReasoningProvider.new, riffer_reasoning_level: :high)).
        must_equal({ reasoning: { budget: 24_576 } })
    end

    it "falls back to the provider default for a level the entry does not define" do
      use_catalog({ "default_reasoning/riffer-1" => { "reasoning" => { "low" => { "reasoning" => "catalog" } } } })

      expect(sent_options(DefaultReasoningProvider.new, riffer_reasoning_level: :high)).must_equal default_fragment
    end

    it "resolves the catalog entry through an alias" do
      entry = { "aliases" => ["default_reasoning/prod"], "reasoning" => { "low" => { "reasoning" => "aliased" } } }
      use_catalog({ "openai/gpt-5.1" => entry })
      options = sent_options(DefaultReasoningProvider.new, model: "prod", riffer_reasoning_level: :low)

      expect(options).must_equal({ reasoning: "aliased" })
    end

    it "deep-merges caller options over the fragment" do
      fragment = { "output_config" => { "effort" => "low" }, "max_tokens" => 5120 }
      use_catalog({ "default_reasoning/riffer-1" => { "reasoning" => { "low" => fragment } } })
      options = sent_options(
        DefaultReasoningProvider.new,
        riffer_reasoning_level: :low,
        output_config: { format: "json" },
        max_tokens: 8000,
      )

      expect(options).must_equal({ output_config: { effort: "low", format: "json" }, max_tokens: 8000 })
    end

    it "lets a caller value replace a fragment value at the same key" do
      options = sent_options(DefaultReasoningProvider.new, riffer_reasoning_level: :low, reasoning: "none")

      expect(options).must_equal({ reasoning: "none" })
    end

    it "accepts the level as a String" do
      options = sent_options(DefaultReasoningProvider.new, riffer_reasoning_level: "high")

      expect(options).must_equal default_fragment
    end

    it "raises when neither the catalog nor the provider maps the level" do
      error = expect { sent_options(NoDefaultReasoningProvider.new, riffer_reasoning_level: :low) }.
        must_raise Riffer::ArgumentError

      expect(error.message).must_equal(
        "No reasoning mapping for no_default_reasoning/riffer-1 at level :low. " \
        "Add one in a catalog file (see docs/CATALOG.md).",
      )
    end

    it "uses the catalog when the provider has no default" do
      use_catalog({ "no_default_reasoning/riffer-1" => { "reasoning" => { "off" => { "thinking" => false } } } })

      expect(sent_options(NoDefaultReasoningProvider.new, riffer_reasoning_level: :off)).must_equal({ thinking: false })
    end

    it "raises on an unknown level" do
      error = expect { sent_options(DefaultReasoningProvider.new, riffer_reasoning_level: :minimal) }.
        must_raise Riffer::ArgumentError

      expect(error.message).must_match(/\Ariffer_reasoning_level must be one of off, low, medium, high, xhigh, max/)
    end

    it "applies the fragment to stream_text" do
      provider = DefaultReasoningProvider.new
      provider.stream_text(prompt: "Hello", model: "riffer-1", riffer_reasoning_level: :high).to_a

      expect(provider.calls.last[:reasoning]).must_equal default_fragment[:reasoning]
    end

    it "leaves options untouched without a level" do
      expect(sent_options(DefaultReasoningProvider.new, temperature: 0.2)).must_equal({ temperature: 0.2 })
    end
  end
end
