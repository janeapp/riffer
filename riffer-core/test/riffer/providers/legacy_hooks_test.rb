# frozen_string_literal: true

require "test_helper"

class OldHooksProvider < Riffer::Providers::Base
  private

  def build_request_params(messages, model, options)
    { text: messages.last.content, model: model, temperature: options.delete(:temperature), rest: options.keys }
  end

  def execute_generate(params)
    params
  end

  def execute_stream(params, yielder)
    extract_tool_calls(params).each do |call|
      yielder << Riffer::StreamEvents::ToolCallDone.new(
        item_id: call.call_id, call_id: call.call_id, name: call.name, arguments: call.arguments,
      )
    end
    yielder << Riffer::StreamEvents::TokenUsageDone.new(token_usage: extract_token_usage(params))
  end

  def extract_token_usage(_response)
    apply_pricing(Riffer::Providers::TokenUsage.new(input_tokens: 1_000_000, output_tokens: 0))
  end

  def extract_content(response)
    "#{response} #{@current_model}"
  end

  def extract_tool_calls(_response)
    name = decode_tool_name("calendar__list", tools: @current_tools)
    [Riffer::Messages::Assistant::ToolCall.new(call_id: "c_1", name: name, arguments: "{}")]
  end
end

describe Riffer::Providers::LegacyHooks do
  let(:catalog) do
    pricing = ->(input) { { pricing: Riffer::Catalog::Rates.new(input: input, output: 0.0) } }
    Riffer::Catalog.new(models: { "old/cheap" => pricing.call(1.0), "old/dear" => pricing.call(5.0) }, aliases: {})
  end
  let(:list_tool) { stub_tool("ListEvents") { identifier "calendar/list" } }
  let(:response) { Riffer::Providers::TokenUsage.new(input_tokens: 1_000_000, output_tokens: 0) }

  after { Riffer::Providers::Repository.unregister(:old) }

  def build(provider_class, **arguments)
    Riffer::Providers::Repository.register(:old) { provider_class }
    provider_class.new(catalog: catalog, **arguments)
  end

  def generate(provider, **options)
    allow_deprecations { provider.generate_text(prompt: "Hi", model: "cheap", **options) }
  end

  def summarize(events)
    [
      events.grep(Riffer::StreamEvents::ToolCallDone).map(&:name),
      events.grep(Riffer::StreamEvents::TokenUsageDone).map { |event| event.token_usage.cost },
    ]
  end

  it "generates with old hooks that read the current tools and model" do
    message = generate(build(OldHooksProvider), tools: [list_tool])

    expect(message.content).must_match(/"?text"?.*Hi.* cheap\z/)
    expect(message.tool_calls.map(&:name)).must_equal ["calendar/list"]
    expect(message.token_usage.cost).must_equal 1.0
  end

  it "lets an old build_request_params change its options in place" do
    message = generate(build(OldHooksProvider), temperature: 0.5, top_p: 1)

    expect(message.content).must_match(/temperature.*0\.5.*rest.*\[:top_p\]/)
  end

  it "gives each stream its own tools and model when they're opened before either is read" do
    provider = build(OldHooksProvider)
    first, second = allow_deprecations do
      [
        provider.stream_text(prompt: "Hi", model: "cheap", tools: [list_tool]),
        provider.stream_text(prompt: "Hi", model: "dear"),
      ]
    end

    expect(summarize(first.to_a)).must_equal [["calendar/list"], [1.0]]
    expect(summarize(second.to_a)).must_equal [["calendar__list"], [5.0]]
  end

  it "adds the request to an old hook's super calls" do
    provider_class = Class.new(Riffer::Providers::Mock) do
      private

      def build_request_params(messages, model, options)
        super(messages, "#{model}-turbo", options.merge(added: true))
      end

      def execute_stream(params, yielder)
        super
        yield_provider_metadata(yielder, { "seen" => "yes" })
      end
    end
    provider = build(provider_class, responses: [{ token_usage: response }, { token_usage: response }])
    message = generate(provider)
    events = allow_deprecations { provider.stream_text(prompt: "Hi", model: "dear").to_a }

    expect(provider.calls.first.slice(:model, :added)).must_equal({ model: "cheap-turbo", added: true })
    expect(message.token_usage.cost).must_equal 1.0
    expect(summarize(events).last).must_equal [5.0]
    expect(events.grep(Riffer::StreamEvents::ProviderMetadataDone).size).must_equal 1
  end

  it "adapts old hooks from parents, mixins and prepended modules together" do
    trail = []
    tracer = lambda do |label|
      Module.new do
        define_method(:extract_token_usage) do |response|
          trail << label
          super(response)
        end
      end
    end
    parent = Class.new(Riffer::Providers::Mock) { include tracer.call(:parent_mixin) }
    provider_class = Class.new(parent) do
      include tracer.call(:mixin)
      prepend tracer.call(:prepended)
    end
    provider = build(provider_class, responses: [{ token_usage: response }] * 2)
    costs = Array.new(2) { generate(provider).token_usage.cost }

    expect(costs).must_equal [1.0, 1.0]
    expect(trail).must_equal %i[prepended mixin parent_mixin] * 2
  end

  it "adapts a class's own old hooks behind prepended modules" do
    wrapper = Module.new { def execute_generate(*) = super.merge(wrapped: true) }
    old_override = Module.new do
      def build_request_params(messages, model, options) = super(messages, "#{model}-turbo", options)
      def extract_model(_response) = "named"
    end
    new_override = Module.new { def extract_content(response, request:) = "#{super} #{request.model}!" }
    provider_class = Class.new(OldHooksProvider) do
      prepend wrapper, old_override, new_override

      private

      def execute_generate(params) = super.merge(own: true)
      def extract_content(response) = "#{super} own"
    end
    provider = build(provider_class)
    messages = Array.new(2) { generate(provider, tools: [list_tool]) }

    messages.each do |message|
      expect(message.content).must_match(/cheap-turbo.*own.*wrapped.* cheap own cheap!\z/)
      expect(message.model).must_equal "named"
      expect(message.tool_calls.map(&:name)).must_equal ["calendar/list"]
    end
  end

  it "adapts an override that forwards any arguments but no keywords" do
    provider_class = Class.new(Riffer::Providers::Mock) do
      def build_request_params(*) = super
      def execute_generate(*) = super
      def extract_content(*args) = "#{super}!"
      def execute_stream(*) = super
    end
    provider = build(provider_class, responses: [{ content: "Hi" }, { content: "Hi" }])
    events = allow_deprecations { provider.stream_text(prompt: "Hi", model: "cheap").to_a }

    expect(generate(provider).content).must_equal "Hi!"
    expect(events.grep(Riffer::StreamEvents::TextDone).map(&:content)).must_equal ["Hi"]
  end

  it "adapts an old hook with an extra optional argument" do
    provider_class = Class.new(Riffer::Providers::Mock) do
      def extract_content(response, suffix = "!") = "#{super(response)}#{suffix}"
    end

    expect(generate(build(provider_class, responses: [{ content: "Hi" }])).content).must_equal "Hi!"
  end

  it "adapts an old build_request_params that collects its arguments" do
    one_named = Class.new(Riffer::Providers::Mock) do
      def build_request_params(messages, *rest) = super(messages, rest.first, rest.last.merge(top_p: 1))
    end
    none_named = Class.new(Riffer::Providers::Mock) do
      def build_request_params(*arguments) = super(*arguments.first(2), arguments.last.merge(top_p: 1))
    end
    rest_ignored = Class.new(Riffer::Providers::Mock) do
      def build_request_params(messages, *) = super(messages, "cheap", { top_p: 1 })
    end
    providers = [one_named, none_named, rest_ignored].map { |provider_class| build(provider_class) }
    providers.each { |provider| generate(provider) }

    expect(providers.map { |provider| provider.calls.last[:top_p] }).must_equal [1, 1, 1]
  end

  it "passes an old hook's own keywords to it, from a hook or a super call" do
    parent = Class.new(Riffer::Providers::Mock) do
      def build_request_params(messages, model, options, top_p: 0) = super(messages, model, { **options, top_p: top_p })
      def extract_content(response, suffix: "") = "#{super(response)}#{suffix}"
      def extract_parts(response) = [Riffer::Messages::Assistant::TextPart.new(extract_content(response, suffix: "!"))]
    end
    child = Class.new(parent) do
      def build_request_params(messages, model, options) = super(messages, model, options, top_p: 1)
      def extract_content(response, suffix: "") = super(response, suffix: "?#{suffix}")
    end
    provider = build(child)
    provider.stub_response("Hi")

    expect(generate(provider).content).must_equal "Hi?!"
    expect(provider.calls.last[:top_p]).must_equal 1
  end

  it "passes an old build_request_params's extra argument to it" do
    parent = Class.new(Riffer::Providers::Mock) do
      def build_request_params(messages, model, options, top_p = 0)
        super(messages, model, { **options, top_p: top_p })
      end
    end
    child = Class.new(parent) do
      def build_request_params(messages, model, options) = super(messages, model, options, 1)
    end
    provider = build(child)
    generate(provider)

    expect(provider.calls.last[:top_p]).must_equal 1
  end

  it "passes a moved hook's own keywords to it while another hook is old" do
    provider_class = Class.new(Riffer::Providers::Mock) do
      def extract_model(_response) = "named"
      def extract_content(response, request:, trim: false) = trim ? super(response, request: request).strip : super

      def extract_parts(response, request:)
        [Riffer::Messages::Assistant::TextPart.new(extract_content(response, request: request, trim: true))]
      end
    end

    expect(generate(build(provider_class, responses: [{ content: " Hi " }])).content).must_equal "Hi"
  end

  it "passes a hook's block to it, from a hook or a super call" do
    parent = Class.new(Riffer::Providers::Mock) do
      def extract_content(response) = block_given? ? yield(super) : "no block"
    end
    child = Class.new(parent) do
      def extract_content(response, &) = "#{super}?"

      def extract_parts(response)
        [Riffer::Messages::Assistant::TextPart.new(extract_content(response) { |text| "#{text}!" })]
      end
    end

    expect(generate(build(child, responses: [{ content: "Hi" }])).content).must_equal "Hi!?"
  end

  it "accepts a super call that leaves the braces off the last hash" do
    provider_class = Class.new(OldHooksProvider) do
      private

      def build_request_params(messages, model, options) = super(messages, model, **options, top_p: 1)
      def execute_generate(params) = super(**params, sent: true)
    end
    middle = Class.new(provider_class) { def execute_generate(params) = super(**params, wrapped: true) }

    expect(generate(build(middle)).content).must_match(/top_p.*wrapped.*sent/)
  end

  it "adds no more adapters on later calls" do
    provider = build(Class.new(OldHooksProvider) { prepend(Module.new { def execute_generate(*) = super }) })
    ancestors = Array.new(3) do
      generate(provider)
      provider.singleton_class.ancestors
    end

    expect(ancestors.uniq.size).must_equal 1
  end

  it "lets a hook with the request call super into an old one" do
    parent = Class.new(Riffer::Providers::Mock) { def extract_content(response) = "#{super} old" }
    provider_class = Class.new(parent) { def extract_content(response, request:) = "#{super} #{request.model}" }
    provider = build(provider_class, responses: [{ content: "Hi" }])

    expect(generate(provider).content).must_equal "Hi old cheap"
  end

  it "lets an old hook call one that already takes the request" do
    provider_class = Class.new(OldHooksProvider) do
      private

      def execute_stream(params, yielder)
        yielder << Riffer::StreamEvents::TextDone.new(extract_content(params))
      end

      def extract_content(_response, request:) = "moved #{request.model}"
    end
    events = allow_deprecations { build(provider_class).stream_text(prompt: "Hi", model: "cheap").to_a }

    expect(events.map(&:content)).must_equal ["moved cheap"]
  end

  it "gives an old hook the current tools and model when a hook that takes the request calls it" do
    provider_class = Class.new(OldHooksProvider) do
      private

      def execute_stream(params, yielder, request:)
        call = extract_tool_calls(params).first
        yielder << Riffer::StreamEvents::ToolCallDone.new(
          item_id: call.call_id, call_id: call.call_id, name: call.name, arguments: call.arguments,
        )
        yielder << Riffer::StreamEvents::TokenUsageDone.new(token_usage: extract_token_usage(params))
      end
    end
    provider = build(provider_class)
    first, second = allow_deprecations do
      [
        provider.stream_text(prompt: "Hi", model: "cheap", tools: [list_tool]),
        provider.stream_text(prompt: "Hi", model: "dear"),
      ]
    end

    expect(summarize(first.to_a)).must_equal [["calendar/list"], [1.0]]
    expect(summarize(second.to_a)).must_equal [["calendar__list"], [5.0]]
  end

  it "lets a parent's old hook call a subclass's hook that takes the request" do
    provider_class = Class.new(OldHooksProvider) do
      def extract_tool_calls(_response, request:)
        [Riffer::Messages::Assistant::ToolCall.new(call_id: "c_1", name: request.model, arguments: "{}")]
      end
    end
    generate(build(OldHooksProvider))
    provider = build(provider_class)
    events = allow_deprecations { provider.stream_text(prompt: "Hi", model: "cheap").to_a }

    expect(summarize(events).first).must_equal ["cheap"]
    assert_respond_to provider, :extract_tool_calls
  end

  it "leaves a direct call to an old hook working on an instance that hasn't made a request" do
    provider_class = Class.new(Riffer::Providers::Mock) { def extract_content(response) = "direct #{response}" }
    generate(build(provider_class))

    expect(provider_class.new.extract_content("call")).must_equal "direct call"
  end

  it "leaves a direct call to an old hook that calls super working on an instance that hasn't made a request" do
    parent = Class.new(Riffer::Providers::Mock) { def extract_content(response) = "direct #{response}" }
    provider_class = Class.new(parent) { def extract_content(response) = "#{super}!" }
    generate(build(provider_class))

    expect(provider_class.new.extract_content("call")).must_equal "direct call!"
  end

  it "adapts an old hook defined on one instance" do
    provider = build(Riffer::Providers::Mock)
    provider.define_singleton_method(:execute_generate) { |params| super(params).merge(content: "stubbed") }

    expect(generate(provider).content).must_equal "stubbed"
  end

  it "keeps an old hook private" do
    provider = build(OldHooksProvider)
    generate(provider)

    refute_respond_to provider, :execute_generate
  end

  it "reports one deprecation per call, naming every old hook" do
    events = []
    Riffer.config.deprecations = ->(event) { events << event }
    build(Class.new(OldHooksProvider)).generate_text(prompt: "Hi", model: "cheap")

    expect(events.map(&:id)).must_equal [:provider_hook_arguments]
    expect(events.first.location).must_include __FILE__
    expect(events.first.message.scan(/OldHooksProvider#(\w+)/).flatten).must_equal %w[
      build_request_params execute_generate execute_stream extract_token_usage extract_content extract_tool_calls
    ]
  ensure
    reset_riffer_config!
  end

  it "reports nothing for hooks that take the request or any arguments" do
    provider_class = Class.new(Riffer::Providers::Mock) do
      def build_request_params(request) = super(request.with(options: {}))
      def execute_generate(...) = super.merge(content: "Hi")
      def extract_model(*, **) = super
      def extract_content(response, request:) = "#{super}!"
    end

    expect(build(provider_class).generate_text(prompt: "Hi", model: "cheap").content).must_equal "Hi!"
  end
end
