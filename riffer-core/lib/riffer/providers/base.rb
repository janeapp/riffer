# frozen_string_literal: true
# rbs_inline: enabled

require "json"

class Riffer::Providers::Base
  # @rbs @client: untyped
  # @rbs @constructor_client: untyped
  # @rbs @constructor_catalog: Riffer::Catalog?
  # @rbs @constructor_settings: Hash[Symbol, untyped]?
  # @rbs self.@semconv_provider_name: String?

  WIRE_SEPARATOR = Riffer::Wire::TOOL_NAME_SEPARATOR #: String

  # @rbs (?String? _model) -> singleton(Riffer::Skills::Adapter)
  def self.skills_adapter(_model = nil)
    Riffer::Skills::MarkdownAdapter
  end

  # @rbs return: String
  def self.semconv_provider_name
    # Anonymous classes stay uncached: a class assigned to a constant
    # later must pick up its real name, not a frozen "unknown".
    class_name = name or return "unknown"

    # A default rather than NotImplementedError, so enabling tracing never
    # breaks an otherwise-working custom provider.
    @semconv_provider_name ||= Riffer::Helpers::Identifier.derive(class_name.split("::").last)
  end

  # @rbs api_key: String?
  # @rbs base_url: String?
  # @rbs client: untyped
  # @rbs catalog: Riffer::Catalog?
  # @rbs return: void
  def initialize(api_key: nil, base_url: nil, client: nil, catalog: nil)
    @constructor_client = client
    @constructor_catalog = catalog
    @constructor_settings = string_settings(api_key: api_key, base_url: base_url)
  end

  # Subclasses hold credentials in ivars, which the default inspect would print.
  #
  # @rbs return: String
  def inspect
    "#<#{self.class.name}>"
  end

  # @rbs prompt: String?
  # @rbs system: String?
  # @rbs messages: Array[Hash[Symbol, untyped] | Riffer::Messages::Base]?
  # @rbs model: String?
  # @rbs files: Array[Hash[Symbol, untyped] | Riffer::Messages::User::FilePart]?
  # @rbs **options: untyped
  # @rbs return: Riffer::Messages::Assistant
  def generate_text(prompt: nil, system: nil, messages: nil, model: nil, files: nil, **options)
    validate_input!(prompt: prompt, system: system, messages: messages)
    messages = normalize_messages(prompt: prompt, system: system, messages: messages, files: files)
    validate_normalized_messages!(messages)
    validate_files!(messages)
    messages = with_structured_output_prompt(merge_consecutive_messages(messages), options[:structured_output])
    options = copy_tool_lists(apply_reasoning(model, options))
    gateway_tools = gateway_deferred_tools(options)
    request = build_request(messages, model, options)
    params = build_request_params(request)

    in_chat_span(model, messages, options) do |span|
      header_metadata = {} #: Hash[String, String]
      response = execute_generate(params, request: request) do |headers|
        header_metadata.merge!(provider_metadata_from_headers(headers, request: request))
      end

      parts = Riffer::Providers::DeferredToolGateway.unwrap_parts(
        extract_parts(response, request: request), gateway_tools, tools: decodable_tools(request),
      )
      content = parts.filter_map { |part| part.text if part.is_a?(Riffer::Messages::Assistant::TextPart) }.join
      tool_calls = parts.grep(Riffer::Messages::Assistant::ToolCall) #: Array[Riffer::Messages::Assistant::ToolCall]
      token_usage = extract_token_usage(response, request: request)
      finish_reason = extract_finish_reason(response, request: request)
      response_model = extract_model(response, request: request) || model
      structured_output = parse_structured_output(content) if options[:structured_output] && tool_calls.empty?

      Riffer::Tracing.record_usage(span, token_usage)
      record_finish_reason(span, finish_reason&.reason, finish_reason&.raw)
      record_response_model(span, response_model)
      capture_output(span, content: content, tool_calls: tool_calls, finish_reason: finish_reason&.reason)

      Riffer::Messages::Assistant.new(
        parts: parts,
        token_usage: token_usage,
        structured_output: structured_output,
        finish_reason: finish_reason&.reason,
        finish_reason_raw: finish_reason&.raw,
        provider_metadata: header_metadata.merge(extract_provider_metadata(response, params, request: request)),
        model: response_model,
      )
    end
  end

  # @rbs prompt: String?
  # @rbs system: String?
  # @rbs messages: Array[Hash[Symbol, untyped] | Riffer::Messages::Base]?
  # @rbs model: String?
  # @rbs files: Array[Hash[Symbol, untyped] | Riffer::Messages::User::FilePart]?
  # @rbs **options: untyped
  # @rbs return: Enumerator[Riffer::StreamEvents::Base, void]
  def stream_text(prompt: nil, system: nil, messages: nil, model: nil, files: nil, **options)
    validate_input!(prompt: prompt, system: system, messages: messages)
    messages = normalize_messages(prompt: prompt, system: system, messages: messages, files: files)
    validate_normalized_messages!(messages)
    validate_files!(messages)
    messages = with_structured_output_prompt(merge_consecutive_messages(messages), options[:structured_output])
    options = copy_tool_lists(apply_reasoning(model, options))
    gateway_tools = gateway_deferred_tools(options)
    request = build_request(messages, model, options)
    params = build_request_params(request)

    # The enumerator body runs in its own fiber, where the fiber-local OTEL
    # context is empty — capture here so the chat span parents to the caller's
    # trace.
    trace_context = Riffer::Tracing.current_context
    Enumerator.new do |yielder|
      Riffer::Tracing.with_context(trace_context) do
        in_chat_span(model, messages, options) do |span|
          sink = span.recording? ? Riffer::Tracing::StreamRecorder.new(yielder) : yielder
          # Outside the recorder, so traces record the unwrapped calls too.
          unwrapping_sink = Riffer::Providers::DeferredToolGateway.unwrapping_sink(
            sink, gateway_tools, tools: decodable_tools(request),
          )
          execute_stream(params, unwrapping_sink, request: request) do |headers|
            yield_provider_metadata(unwrapping_sink, provider_metadata_from_headers(headers, request: request))
          end
          record_stream_outcome(span, sink, model) if sink.is_a?(Riffer::Tracing::StreamRecorder)
        end
      end
    end
  end

  # @rbs (Riffer::Messages::User::FilePart _file) -> Symbol
  def file_delivery(_file)
    :url
  end

  private

  # The agent downloads before calling the provider, so a file still missing
  # its data here is the caller's to supply.
  #
  # @rbs messages: Array[Riffer::Messages::Base]
  # @rbs return: void
  def validate_files!(messages)
    user_messages = messages.grep(Riffer::Messages::User) #: Array[Riffer::Messages::User]
    user_messages.flat_map(&:files).each do |file|
      delivery = file_delivery(file)
      case delivery
      when :unsupported
        raise Riffer::FileUnsupportedError, "Provider does not support user message file attachments"
      when :url, :base64, :bytes
        next unless file.missing_data_for?(delivery)

        raise Riffer::FileDataMissingError,
              "#{self.class} sends this file as #{delivery} and it has no data; pass data: or bytes:, " \
              "or send it through an agent with config.files.allow_downloads"
      else
        raise Riffer::ArgumentError, "Unknown file_delivery result #{delivery.inspect} from #{self.class}"
      end
    end
  end

  # @rbs gem_name: String
  # @rbs return: true
  def depends_on(gem_name)
    Riffer::Helpers::Dependencies.depends_on(gem_name)
  end

  # @rbs return: untyped
  def client
    configured = @constructor_client || fallback_client
    # Resolved on every call, never memoized, so a Proc can vary the client by
    # process or credential lifetime.
    return Riffer::Helpers::CallOrValue.resolve(configured) if configured

    @client ||= build_client
  end

  # @rbs return: untyped
  def fallback_client
    # A configured client carries its own credentials, so using it would ignore the constructor's.
    config_section&.client if constructor_settings.empty?
  end

  # @rbs return: Symbol?
  def config_key
    nil
  end

  # @rbs return: untyped
  def config_section
    key = config_key
    Riffer.config.public_send(key) if key
  end

  # @rbs return: Hash[Symbol, untyped]
  def constructor_settings
    @constructor_settings || {}
  end

  # @rbs **settings: untyped
  # @rbs return: Hash[Symbol, String]
  def string_settings(**settings)
    settings.each { |name, value| Riffer::Helpers::Validate.optional_string(value, attribute: name.to_s) }.compact
  end

  # @rbs name: Symbol
  # @rbs env: String?
  # @rbs return: untyped
  def resolve_setting(name, env: nil)
    constructor_settings[name] || config_section&.public_send(name) || (env && ENV.fetch(env, nil))
  end

  # @rbs return: Riffer::Catalog
  def model_catalog
    @constructor_catalog || Riffer.config.catalog
  end

  # @rbs return: String
  def label
    raise NotImplementedError, "Subclasses must implement #build_client, or #label"
  end

  # @rbs return: String
  def default_base_url
    raise NotImplementedError, "Subclasses must implement #build_client, or #default_base_url"
  end

  # @rbs return: untyped
  def client_class
    raise NotImplementedError, "Subclasses must implement #build_client, or #client_class"
  end

  # @rbs return: String?
  def api_key_env
    key = config_key
    "#{key.upcase}_API_KEY" if key
  end

  # @rbs return: Array[String]
  def api_key_sources
    [
      "pass api_key:",
      ("set config.#{config_key}.api_key" if config_key),
      ("set #{api_key_env}" if api_key_env),
    ].compact
  end

  # @rbs return: untyped
  def build_client
    api_key = resolve_setting(:api_key, env: api_key_env)
    raise Riffer::ArgumentError, "#{label} requires an API key: #{api_key_sources.join(', or ')}" unless api_key

    base_url = resolve_setting(:base_url) || default_base_url
    client_class.new(api_key: api_key, base_url: base_url, label: label)
  end

  # @rbs messages: Array[Riffer::Messages::Base]
  # @rbs model: String?
  # @rbs options: Hash[Symbol, untyped]
  # @rbs return: Riffer::Providers::Request
  def build_request(messages, model, options)
    Riffer::Providers::Request.new(
      messages: gateway_messages(messages, options).freeze,
      model: model,
      options: request_options(options, messages).freeze,
    )
  end

  # @rbs options: Hash[Symbol, untyped]
  # @rbs return: Hash[Symbol, untyped]
  def copy_tool_lists(options)
    # A stream decodes tool names as it's read, when the caller may have changed the lists it passed.
    options.merge(options.slice(:tools, :deferred_tools).transform_values(&:dup))
  end

  # @rbs request: Riffer::Providers::Request
  # @rbs return: Array[singleton(Riffer::Tool)]
  def decodable_tools(request)
    (request.options[:tools] || []) + (request.options[:deferred_tools] || [])
  end

  # @rbs options: Hash[Symbol, untyped]
  # @rbs return: Array[singleton(Riffer::Tool)]
  def gateway_deferred_tools(options)
    gateway?(options) ? options[:deferred_tools] || [] : []
  end

  # @rbs options: Hash[Symbol, untyped]
  # @rbs return: bool
  def gateway?(options)
    options[:riffer_deferred_tools_strategy] == :gateway
  end

  # @rbs messages: Array[Riffer::Messages::Base]
  # @rbs options: Hash[Symbol, untyped]
  # @rbs return: Array[Riffer::Messages::Base]
  def gateway_messages(messages, options)
    gateway?(options) ? Riffer::Providers::DeferredToolGateway.wrap_messages(messages) : messages
  end

  # @rbs name: String
  # @rbs return: String
  def encode_tool_name(name)
    Riffer::Wire.encode_tool_name(name)
  end

  # @rbs wire_name: String
  # @rbs tools: Array[singleton(Riffer::Tool)]
  # @rbs return: String
  def decode_tool_name(wire_name, tools:)
    Riffer::Wire.decode_tool_name(wire_name, tools: tools)
  end

  # @rbs options: Hash[Symbol, untyped]
  # @rbs return: void
  def reject_native_deferred_tools!(options)
    return if (options[:deferred_tools] || []).empty?

    raise Riffer::ArgumentError,
          "#{self.class} does not load deferred tools natively; " \
          "use deferred_tools(..., strategy: :gateway) to load them through a gateway tool"
  end

  # @rbs return: Array[Symbol]
  def unsupported_options
    []
  end

  # @rbs name: Symbol
  # @rbs return: bool
  def supports_option?(name)
    !unsupported_options.include?(name)
  end

  # @rbs options: Hash[Symbol, untyped]
  # @rbs return: void
  def reject_unsupported_options!(options)
    reject_native_deferred_tools!(options) unless supports_option?(:deferred_tools)

    # An agent passes +tools+ on every request, as an empty list when it has none.
    requested = unsupported_options.reject do |name|
      value = options[name]
      value.nil? || (value.is_a?(Array) && value.empty?)
    end
    return if requested.empty?

    raise Riffer::ArgumentError, "#{self.class} does not support #{requested.join(', ')}"
  end

  # @rbs request: Riffer::Providers::Request
  # @rbs return: Hash[Symbol, untyped]
  def build_request_params(request)
    raise NotImplementedError, "Subclasses must implement #build_request_params"
  end

  # Call the block with each HTTP response's headers to support
  # +provider_metadata_from_headers+.
  #
  # @rbs params: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs &on_response_headers: ?(Hash[String, String]) -> void
  # @rbs return: untyped
  def execute_generate(params, request:, &on_response_headers)
    raise NotImplementedError, "Subclasses must implement #execute_generate"
  end

  # @rbs params: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs request: Riffer::Providers::Request
  # @rbs &on_response_headers: ?(Hash[String, String]) -> void
  # @rbs return: void
  def execute_stream(params, yielder, request:, &on_response_headers)
    raise NotImplementedError, "Subclasses must implement #execute_stream"
  end

  # @rbs response: untyped
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Riffer::Providers::TokenUsage?
  def extract_token_usage(response, request:)
    raise NotImplementedError, "Subclasses must implement #extract_token_usage"
  end

  # @rbs usage: Riffer::Providers::TokenUsage
  # @rbs model: String?
  # @rbs return: Riffer::Providers::TokenUsage
  def apply_pricing(usage, model)
    rates = pricing_rates(model)
    return usage unless rates

    cost = rates.cost_for(
      input_tokens: usage.input_tokens,
      output_tokens: usage.output_tokens,
      cache_read_tokens: usage.cache_read_tokens,
      cache_write_tokens: usage.cache_write_tokens,
    )
    Riffer::Providers::TokenUsage.new(
      input_tokens: usage.input_tokens,
      output_tokens: usage.output_tokens,
      cache_write_tokens: usage.cache_write_tokens,
      cache_read_tokens: usage.cache_read_tokens,
      cost: cost,
    )
  end

  # @rbs model: String?
  # @rbs return: Riffer::Catalog::Rates?
  def pricing_rates(model)
    return nil unless model

    key = catalog_key(model)
    return nil unless key

    model_catalog.rates_for(key)
  end

  # @rbs model: String
  # @rbs return: String?
  def catalog_key(model)
    provider_key = Riffer::Providers::Repository.key_for(self.class)
    "#{provider_key}/#{model}" if provider_key
  end

  # A catalog fragment beats the provider default per level; the caller's
  # options are merged over either, so +model_options+ always wins.
  #
  # @rbs model: String?
  # @rbs options: Hash[Symbol, untyped]
  # @rbs return: Hash[Symbol, untyped]
  def apply_reasoning(model, options)
    value = options[:riffer_reasoning_level]
    return options if value.nil?

    level = value.to_s.to_sym
    levels = Riffer::Agent::Config::REASONING_LEVELS
    unless levels.include?(level)
      raise Riffer::ArgumentError, "riffer_reasoning_level must be one of #{levels.join(', ')}, got #{value.inspect}"
    end

    key = model && catalog_key(model)
    fragment = (key && model_catalog.reasoning_options(key, level)) || default_reasoning_options(level)
    unless fragment
      raise Riffer::ArgumentError,
            "No reasoning mapping for #{key || model.inspect} at level #{level.inspect}. " \
            "Add one in a catalog file (see docs/CATALOG.md)."
    end

    # A copy, since catalog fragments are frozen and providers may edit nested params.
    deep_merge(Riffer::Helpers::DeepDup.call(fragment), options.merge(riffer_reasoning_level: level))
  end

  # Maps a level onto the provider's own reasoning params when the catalog has
  # no entry; +nil+ means riffer raises before the request.
  #
  # @rbs (Symbol _level) -> Hash[Symbol, untyped]?
  def default_reasoning_options(_level)
    nil
  end

  # @rbs base: Hash[Symbol, untyped]
  # @rbs override: Hash[Symbol, untyped]
  # @rbs return: Hash[Symbol, untyped]
  def deep_merge(base, override)
    base.merge(override) do |_key, base_value, override_value|
      base_value.is_a?(Hash) && override_value.is_a?(Hash) ? deep_merge(base_value, override_value) : override_value
    end
  end

  # @rbs (untyped _response, request: Riffer::Providers::Request) -> Riffer::Providers::FinishReason?
  def extract_finish_reason(_response, request:)
    # Optional hook, so providers that don't report a finish reason stay valid.
    nil
  end

  # For an adapter that knows more about the response than riffer does, such as which upstream
  # served it. +params+ is the request as sent, for an adapter that decides the upstream from it.
  #
  # @rbs (untyped _response, Hash[Symbol, untyped] _params, request: Riffer::Providers::Request) -> Hash[String, String]
  def extract_provider_metadata(_response, _params, request:)
    {}
  end

  # The pairs returned are saved on the assistant message with the history, and
  # +extract_provider_metadata+ wins on a shared key.
  #
  # @rbs (Hash[String, String] _headers, request: Riffer::Providers::Request) -> Hash[String, String]
  def provider_metadata_from_headers(_headers, request:)
    {}
  end

  # @rbs method_name: Symbol
  # @rbs path: String
  # @rbs body: Hash[Symbol, untyped]
  # @rbs on_response_headers: (^(Hash[String, String]) -> void)?
  # @rbs &: ?(String, Hash[String, String]) -> void
  # @rbs return: untyped
  def call_client(method_name, path, body, on_response_headers: nil)
    # Read once, since a Proc can return a different object on each call.
    target = client #: untyped
    headers = {} #: Hash[String, String]
    keywords = {} #: Hash[Symbol, untyped]
    if accepts_response_headers?(target, method_name)
      keywords[:on_response_headers] = lambda do |response_headers|
        headers = response_headers
        on_response_headers&.call(response_headers)
      end
    end
    on_chunk = (proc { |chunk| yield chunk, headers } if block_given?)
    target.public_send(method_name, path, body, **keywords, &on_chunk)
  end

  # A configured client may be any object with +post+ and +post_stream+, so only
  # a method that names the keyword gets it: one that forwards its arguments may
  # wrap a method that rejects it.
  #
  # @rbs target: untyped
  # @rbs method_name: Symbol
  # @rbs return: bool
  def accepts_response_headers?(target, method_name)
    parameters = begin
      target.method(method_name).parameters
    rescue NameError
      # Mocks and method_missing objects have no method to inspect.
      [] #: Array[untyped]
    end
    parameters.include?(%i[key on_response_headers]) || parameters.include?(%i[keyreq on_response_headers])
  end

  # @rbs (untyped _response, request: Riffer::Providers::Request) -> String?
  def extract_model(_response, request:)
    # Optional hook, so providers that don't report a model stay valid; the requested one stands in.
    nil
  end

  # Override when the provider interleaves blocks in one turn and needs them back in that order.
  #
  # @rbs response: untyped
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Array[Riffer::Messages::Assistant::TextPart
  #    | Riffer::Messages::Assistant::ReasoningPart
  #    | Riffer::Messages::Assistant::ToolCall
  #    | Riffer::Messages::Assistant::ServerToolPart]
  def extract_parts(response, request:)
    Riffer::Messages::Assistant.new(
      extract_content(response, request: request),
      tool_calls: extract_tool_calls(response, request: request),
      reasoning: extract_reasoning(response, request: request),
    ).parts
  end

  # @rbs (untyped _response, request: Riffer::Providers::Request) -> Array[Riffer::Messages::Assistant::ReasoningPart]
  def extract_reasoning(_response, request:)
    # Optional hook, so providers that don't expose replayable reasoning stay valid.
    []
  end

  # @rbs response: untyped
  # @rbs request: Riffer::Providers::Request
  # @rbs return: String
  def extract_content(response, request:)
    raise NotImplementedError, "Subclasses must implement #extract_content"
  end

  # @rbs response: untyped
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Array[Riffer::Messages::Assistant::ToolCall]
  def extract_tool_calls(response, request:)
    raise NotImplementedError, "Subclasses must implement #extract_tool_calls"
  end

  # A deliberate whitelist — caller options outside it stay off spans.
  REQUEST_PARAM_ATTRIBUTES = {
    temperature: "gen_ai.request.temperature",
    max_tokens: "gen_ai.request.max_tokens",
    max_output_tokens: "gen_ai.request.max_tokens",
    top_p: "gen_ai.request.top_p",
    top_k: "gen_ai.request.top_k",
    frequency_penalty: "gen_ai.request.frequency_penalty",
    presence_penalty: "gen_ai.request.presence_penalty",
    seed: "gen_ai.request.seed",
    stop_sequences: "gen_ai.request.stop_sequences",
  }.freeze #: Hash[Symbol, String]
  private_constant :REQUEST_PARAM_ATTRIBUTES

  # @rbs [R] (String? model, Array[Riffer::Messages::Base] messages, Hash[Symbol, untyped] options)
  #        { (Riffer::Tracing::Otel::Span | Riffer::Tracing::NoOp::Span) -> R } -> R
  def in_chat_span(model, messages, options)
    Riffer::Tracing.in_span(
      model ? "chat #{model}" : "chat",
      attributes: chat_span_attributes(model, options),
      kind: :client,
    ) do |span|
      capture_input(span, messages)
      yield span
    rescue StandardError => e
      # The backend records the exception and error status on the re-raise;
      # error.type is the one semconv attribute it doesn't set.
      span.set_attribute("error.type", e.class.name)
      raise
    end
  end

  # @rbs model: String?
  # @rbs options: Hash[Symbol, untyped]
  # @rbs return: Hash[String, untyped]
  def chat_span_attributes(model, options)
    attributes = {
      "gen_ai.operation.name" => "chat",
      "gen_ai.provider.name" => self.class.semconv_provider_name,
    } #: Hash[String, untyped]
    attributes["gen_ai.request.model"] = model if model

    REQUEST_PARAM_ATTRIBUTES.each do |key, attribute|
      value = options[key]
      attributes[attribute] = value if value
    end

    reasoning_level = options[:riffer_reasoning_level]
    attributes["riffer.request.reasoning_level"] = reasoning_level.to_s if reasoning_level

    attributes.merge(tag_attributes(options[:tags] || {}))
  end

  # @rbs tags: Hash[String, String]
  # @rbs return: Hash[String, String]
  def tag_attributes(tags)
    tags.transform_keys { |key| "riffer.tag.#{key}" }
  end

  # @rbs span: Riffer::Tracing::Otel::Span | Riffer::Tracing::NoOp::Span
  # @rbs reason: Symbol?
  # @rbs raw: String?
  # @rbs return: void
  def record_finish_reason(span, reason, raw)
    return unless reason

    span.set_attribute("gen_ai.response.finish_reasons", [reason.to_s])
    span.set_attribute("riffer.finish_reason.raw", raw) if raw && raw != reason.to_s
  end

  # @rbs span: Riffer::Tracing::Otel::Span | Riffer::Tracing::NoOp::Span
  # @rbs model: String?
  # @rbs return: void
  def record_response_model(span, model)
    span.set_attribute("gen_ai.response.model", model) if model
  end

  # @rbs span: Riffer::Tracing::Otel::Span | Riffer::Tracing::NoOp::Span
  # @rbs recorder: Riffer::Tracing::StreamRecorder
  # @rbs requested_model: String?
  # @rbs return: void
  def record_stream_outcome(span, recorder, requested_model)
    Riffer::Tracing.record_usage(span, recorder.token_usage)
    record_finish_reason(span, recorder.finish_reason, recorder.raw_finish_reason)
    record_response_model(span, recorder.model || requested_model)
    time_to_first_chunk = recorder.time_to_first_chunk
    span.set_attribute("gen_ai.response.time_to_first_chunk", time_to_first_chunk) if time_to_first_chunk
    capture_output(
      span,
      content: recorder.content,
      tool_calls: recorder.tool_calls,
      finish_reason: recorder.finish_reason,
    )
  end

  # @rbs span: Riffer::Tracing::Otel::Span | Riffer::Tracing::NoOp::Span
  # @rbs messages: Array[Riffer::Messages::Base]
  # @rbs return: void
  def capture_input(span, messages)
    return unless capture_messages?(span)

    span.set_attribute("gen_ai.input.messages", Riffer::Tracing::Capture.input_messages(messages))
    system_instructions = Riffer::Tracing::Capture.system_instructions(messages)
    span.set_attribute("gen_ai.system_instructions", system_instructions) if system_instructions
  end

  # @rbs span: Riffer::Tracing::Otel::Span | Riffer::Tracing::NoOp::Span
  # @rbs content: String?
  # @rbs tool_calls: Array[Riffer::Messages::Assistant::ToolCall]
  # @rbs finish_reason: Symbol?
  # @rbs return: void
  def capture_output(span, content:, tool_calls:, finish_reason:)
    return unless capture_messages?(span)

    span.set_attribute(
      "gen_ai.output.messages",
      Riffer::Tracing::Capture.output_messages(
        content: content,
        tool_calls: tool_calls,
        finish_reason: finish_reason,
      ),
    )
  end

  # @rbs span: Riffer::Tracing::Otel::Span | Riffer::Tracing::NoOp::Span
  # @rbs return: bool
  def capture_messages?(span)
    Riffer.config.tracing.capture_messages && span.recording?
  end

  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs text: String
  # @rbs return: void
  def yield_reasoning_done(yielder, text)
    # No +format+, so the reasoning persists for display but is never replayed.
    part = Riffer::Messages::Assistant::ReasoningPart.new(type: :text, text: text)
    yielder << Riffer::StreamEvents::ReasoningDone.new(part)
  end

  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs finish_reason: Riffer::Providers::FinishReason?
  # @rbs model: String?
  # @rbs return: void
  def yield_finish_reason(yielder, finish_reason, model: nil)
    return unless finish_reason

    yielder << Riffer::StreamEvents::FinishReasonDone.new(
      finish_reason: finish_reason.reason,
      raw_finish_reason: finish_reason.raw,
      model: model,
    )
  end

  # The streaming counterpart of +extract_provider_metadata+: a stream has no single response to
  # read it from, so the adapter calls this from +execute_stream+.
  #
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs provider_metadata: Hash[String, String]
  # @rbs return: void
  def yield_provider_metadata(yielder, provider_metadata)
    return if provider_metadata.empty?

    yielder << Riffer::StreamEvents::ProviderMetadataDone.new(provider_metadata: provider_metadata)
  end

  # @rbs content: String
  # @rbs return: Hash[Symbol, untyped]?
  def parse_structured_output(content)
    Riffer::Agent::StructuredOutput::Parser.parse(content)
  end

  # @rbs arguments: String
  # @rbs return: Hash[String, untyped]
  def parse_tool_arguments(arguments)
    return {} if arguments.empty?

    parsed = JSON.parse(arguments)
    return {} unless parsed.is_a?(Hash)

    JSON.generate(parsed)
    parsed
  rescue JSON::ParserError, JSON::GeneratorError
    {}
  end

  # @rbs messages: Array[Riffer::Messages::Base]
  # @rbs structured_output: Riffer::Agent::StructuredOutput?
  # @rbs return: Array[Riffer::Messages::Base]
  def with_structured_output_prompt(messages, structured_output)
    return messages unless structured_output&.prompted?

    # Models follow the schema more reliably at the end of each user turn than in the system prompt.
    instructions = structured_output.prompt_instructions
    messages.map do |message|
      next message unless message.is_a?(Riffer::Messages::User)

      Riffer::Messages::User.new("#{message.content}\n\n#{instructions}", id: message.id, files: message.files)
    end
  end

  # @rbs options: Hash[Symbol, untyped]
  # @rbs messages: Array[Riffer::Messages::Base]
  # @rbs return: Hash[Symbol, untyped]
  def request_options(options, messages)
    gateway = gateway?(options)
    # The tool list stays the same for the whole conversation, so the prompt cache holds.
    carries_gateway = !gateway_deferred_tools(options).empty? ||
                      (gateway && Riffer::Providers::DeferredToolGateway.used_in?(messages))
    options = options.except(:riffer_reasoning_level, :riffer_deferred_tools_strategy)
    # A gateway request must not also load natively.
    options = options.except(:deferred_tools) if gateway
    if carries_gateway
      options = options.merge(tools: (options[:tools] || []) + [Riffer::Providers::DeferredToolGateway::Tool])
    end
    options[:structured_output]&.prompted? ? options.except(:structured_output) : options
  end

  # @rbs messages: Array[Riffer::Messages::Base]
  # @rbs return: Array[Riffer::Messages::Base]
  def merge_consecutive_messages(messages)
    messages.chunk(&:role).flat_map do |role, group|
      next group if role == :tool || group.size == 1

      group.inject { |merged, msg| merged + msg }
    end
  end

  # @rbs prompt: String?
  # @rbs system: String?
  # @rbs messages: Array[Hash[Symbol | String, untyped] | Riffer::Messages::Base]?
  # @rbs return: void
  def validate_input!(prompt:, system:, messages:)
    if messages.nil?
      raise Riffer::ArgumentError, "prompt is required when messages is not provided" if prompt.nil?
    else
      raise Riffer::ArgumentError, "cannot provide both prompt and messages" if prompt
      raise Riffer::ArgumentError, "cannot provide both system and messages" if system
    end
  end

  # @rbs prompt: String?
  # @rbs system: String?
  # @rbs messages: Array[Hash[Symbol, untyped] | Riffer::Messages::Base]?
  # @rbs files: Array[Hash[Symbol, untyped] | Riffer::Messages::User::FilePart]?
  # @rbs return: Array[Riffer::Messages::Base]
  def normalize_messages(prompt:, system:, messages:, files: nil)
    if messages && files && !files.empty?
      raise Riffer::ArgumentError, "cannot provide both files and messages; attach files to individual messages instead"
    end

    return messages.map { |msg| Riffer::Messages::Base.from_hash(msg) } if messages

    result = [] #: Array[Riffer::Messages::Base]
    result << Riffer::Messages::System.new(system) if system
    file_parts = (files || []).map { |f| Riffer::Messages::User::FilePart.from_hash(f) }
    prompt_text = prompt #: String
    result << Riffer::Messages::User.new(prompt_text, files: file_parts)
    result
  end

  # @rbs messages: Array[Riffer::Messages::Base]
  # @rbs return: void
  def validate_normalized_messages!(messages)
    has_user = messages.any?(Riffer::Messages::User)
    raise Riffer::ArgumentError, "messages must include at least one user message" unless has_user
  end
end
