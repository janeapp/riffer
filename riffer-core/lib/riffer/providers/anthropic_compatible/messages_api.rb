# frozen_string_literal: true
# rbs_inline: enabled

require "base64"

class Riffer::Providers::AnthropicCompatible::MessagesAPI < Riffer::Providers::Base
  WEB_SEARCH_TOOL_TYPE = "web_search_20250305" #: String

  # Thinking counts toward the limit, and newer Claude models always think.
  DEFAULT_MAX_TOKENS = 16_000 #: Integer

  FINISH_REASONS = {
    "end_turn" => :stop,
    "stop_sequence" => :stop,
    "max_tokens" => :length,
    "tool_use" => :tool_calls,
    "refusal" => :content_filter,
    "schema_enforcement_failed" => :malformed_output,
    "model_context_window_exceeded" => :context_window,
    # Paused turns are continued here, so this surfaces only once
    # PAUSE_TURN_CONTINUATIONS runs out.
    "pause_turn" => :other,
  }.freeze #: Hash[String, Symbol]

  PAUSE_TURN_CONTINUATIONS = 8 #: Integer
  private_constant :PAUSE_TURN_CONTINUATIONS

  # Only parts carrying this tag are replayed, plus Claude's reasoning from the
  # Bedrock adapter, so reasoning whose signatures the Messages API may not accept
  # never reaches the request. Server tool parts and text parts that keep their
  # block carry it too.
  REASONING_FORMAT = "anthropic-messages-v1" #: String

  # @rbs (?String? _model) -> singleton(Riffer::Skills::Adapter)
  def self.skills_adapter(_model = nil)
    Riffer::Skills::XmlAdapter
  end

  # URL sources take only images and PDFs, so riffer downloads text files.
  #
  # @rbs file: Riffer::Messages::User::FilePart
  # @rbs return: Symbol
  def file_delivery(file)
    file.text? ? :bytes : :url
  end

  private

  # @rbs return: singleton(Riffer::Providers::Anthropic::Client)
  def client_class
    Riffer::Providers::Anthropic::Client
  end

  # @rbs level: Symbol
  # @rbs return: Hash[Symbol, untyped]
  def default_reasoning_options(level)
    return { thinking: { type: "disabled" } } if level == :off

    { thinking: { type: "adaptive" }, output_config: { effort: level.to_s } }
  end

  # Relative to the client's base URL.
  #
  # @rbs (String? _model, stream: bool) -> String
  def messages_path(_model, stream:)
    "v1/messages"
  end

  # @rbs params: Hash[Symbol, untyped]
  # @rbs stream: bool
  # @rbs return: Hash[Symbol, untyped]
  def request_body(params, stream:)
    stream ? params.merge(stream: true) : params
  end

  # @rbs params: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs &on_response_headers: ?(Hash[String, String]) -> void
  # @rbs return: Hash[Symbol, untyped]
  def execute_generate(params, request:, &on_response_headers)
    continue_paused_turn(params) do |turn_params|
      path = messages_path(turn_params[:model], stream: false)
      call_client(:post, path, request_body(turn_params, stream: false), on_response_headers: on_response_headers)
    end
  end

  # The done events cover the whole turn, so they wait until every paused
  # response has been continued.
  #
  # @rbs params: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs request: Riffer::Providers::Request
  # @rbs &on_response_headers: ?(Hash[String, String]) -> void
  # @rbs return: void
  def execute_stream(params, yielder, request:, &on_response_headers)
    message = continue_paused_turn(params) do |turn_params|
      stream_message(turn_params, yielder, request, &on_response_headers)
    end

    text = message[:content].filter_map { |block| block[:text] if block[:type] == "text" }.join
    yielder << Riffer::StreamEvents::TextDone.new(text) unless text.empty?
    finish_reason = extract_finish_reason(message, request: request)
    yield_finish_reason(yielder, finish_reason, model: extract_model(message, request: request))
    usage = extract_token_usage(message, request: request)
    yielder << Riffer::StreamEvents::TokenUsageDone.new(token_usage: usage) if usage
  end

  # @rbs params: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs request: Riffer::Providers::Request
  # @rbs &on_response_headers: ?(Hash[String, String]) -> void
  # @rbs return: Hash[Symbol, untyped]
  def stream_message(params, yielder, request, &on_response_headers)
    stream = Stream.new(tools: decodable_tools(request))
    decoder = Riffer::Wire::SSE.new

    path = messages_path(params[:model], stream: true)
    body = request_body(params, stream: true)
    call_client(:post_stream, path, body, on_response_headers: on_response_headers) do |chunk, headers|
      decoder.feed(chunk) do |data, _event|
        stream.handle(JSON.parse(data, symbolize_names: true), yielder, headers: headers)
      end
    end

    stream.finish!
  end

  # To resume a paused turn, resend the same request with the paused response's
  # content array appended as an assistant message, copied as-is and with nothing after it.
  #
  # @rbs params: Hash[Symbol, untyped]
  # @rbs &: (Hash[Symbol, untyped]) -> Hash[Symbol, untyped]
  # @rbs return: Hash[Symbol, untyped]
  def continue_paused_turn(params)
    response = yield params

    PAUSE_TURN_CONTINUATIONS.times do
      return response unless response[:stop_reason] == "pause_turn"

      paused = { role: "assistant", content: content_blocks(response) }
      request = params.merge(messages: [*params[:messages], paused])
      # The API creates a new sandbox for any request without a container id; pass the
      # paused response's id so the continuation sees the files its code already wrote.
      container_id = response.dig(:container, :id)
      request[:container] = container_id if container_id
      continuation = yield request
      response = response.merge(continuation).merge(
        content: content_blocks(response) + content_blocks(continuation),
        usage: merge_usage(response[:usage], continuation[:usage]),
      )
    end

    response
  end

  # Each request is billed for its own input and output, so the counts add up.
  # A nil count in the later response would replace the running total, so it's dropped.
  #
  # @rbs first: Hash[Symbol, untyped]?
  # @rbs second: Hash[Symbol, untyped]?
  # @rbs return: Hash[Symbol, untyped]?
  def merge_usage(first, second)
    return first || second unless first && second

    first.merge(second.compact) { |_key, a, b| a.is_a?(Integer) && b.is_a?(Integer) ? a + b : b }
  end

  # Claude signs each thinking block over every block before it in the turn, so
  # the blocks go back in the order they came.
  #
  # @rbs response: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Array[Riffer::Messages::Assistant::TextPart
  #    | Riffer::Messages::Assistant::ReasoningPart
  #    | Riffer::Messages::Assistant::ToolCall
  #    | Riffer::Messages::Assistant::ServerToolPart]
  def extract_parts(response, request:)
    content_blocks(response).filter_map do |block|
      case block[:type]
      when "text" then text_part(block)
      when "tool_use"
        Riffer::Messages::Assistant::ToolCall.new(
          call_id: block[:id],
          name: decode_tool_name(block[:name], tools: decodable_tools(request)),
          arguments: (block[:input] || {}).to_json,
        )
      when "server_tool_use", Stream::SERVER_TOOL_RESULT_TYPE then Stream.server_tool_part(block)
      else Stream.reasoning_part(block)
      end
    end
  end

  # The block is kept only when it carries citations, which point into the
  # search results and go back with the text.
  #
  # @rbs block: Hash[Symbol, untyped]
  # @rbs return: Riffer::Messages::Assistant::TextPart
  def text_part(block)
    citations = block[:citations]
    return Riffer::Messages::Assistant::TextPart.new(block[:text].to_s) if citations.nil? || citations.empty?

    Riffer::Messages::Assistant::TextPart.new(block[:text].to_s, data: JSON.generate(block), format: REASONING_FORMAT)
  end

  # @rbs response: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Riffer::Providers::TokenUsage?
  def extract_token_usage(response, request:)
    usage = response[:usage]
    return nil unless usage

    cache_write = usage[:cache_creation_input_tokens]
    cache_read = usage[:cache_read_input_tokens]

    apply_pricing(
      Riffer::Providers::TokenUsage.new(
        # Anthropic's input_tokens excludes the cache buckets; TokenUsage's includes them.
        input_tokens: (usage[:input_tokens] || 0) + (cache_write || 0) + (cache_read || 0),
        output_tokens: usage[:output_tokens] || 0,
        cache_write_tokens: cache_write,
        cache_read_tokens: cache_read,
      ),
      request.model,
    )
  end

  # @rbs response: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Riffer::Providers::FinishReason?
  def extract_finish_reason(response, request:)
    raw = response[:stop_reason]
    return nil unless raw

    Riffer::Providers::FinishReason.new(reason: FINISH_REASONS.fetch(raw, :other), raw: raw)
  end

  # @rbs response: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: String?
  def extract_model(response, request:)
    response[:model]
  end

  # @rbs response: Hash[Symbol, untyped]
  # @rbs return: Array[Hash[Symbol, untyped]]
  def content_blocks(response)
    response[:content] || []
  end

  # @rbs request: Riffer::Providers::Request
  # @rbs return: Hash[Symbol, untyped]
  def build_request_params(request)
    options = request.options
    reject_unsupported_options!(options)
    tools = options[:tools]
    deferred_tools = options[:deferred_tools] || []
    partitioned_messages = partition_messages(request.messages, deferred_tools)
    structured_output = options[:structured_output]
    web_search = options[:web_search]
    tags = options[:tags] || {}

    max_tokens = options.fetch(:max_tokens, DEFAULT_MAX_TOKENS)

    params = {
      model: request.model,
      messages: partitioned_messages[:conversation],
      max_tokens: max_tokens,
      **options.except(:tools, :deferred_tools, :max_tokens, :structured_output, :web_search, :tags),
    } #: Hash[Symbol, untyped]

    params[:system] = partitioned_messages[:system] if partitioned_messages[:system]

    metadata = request_metadata(tags) if supports_option?(:metadata)
    params[:metadata] = metadata if metadata

    client_tools = (tools || []).map { |t| convert_tool(t) }
    api_tools = [*client_tools]
    api_tools << web_search_tool(web_search) if web_search
    # The API answers a request whose tools are all deferred with a 400.
    if api_tools.empty? && !deferred_tools.empty?
      raise Riffer::InvalidToolsError,
            "At least one tool must not be deferred: #{deferred_tools.map(&:name).join(', ')}"
    end

    # Every deferred tool goes on every request, loaded or not, so the tools
    # array never changes and the prompt cache survives a load.
    api_tools.concat(deferred_tools.map { |t| convert_tool(t).merge(defer_loading: true) })

    if structured_output
      # The format wins over caller output_config keys because the run loop
      # validates against it.
      params[:output_config] = { **(params[:output_config] || {}), **structured_output_config(structured_output) }
    end

    params[:tools] = api_tools unless api_tools.empty?

    cache_control = options[:cache_control]
    apply_prefix_cache_breakpoint(params[:system], client_tools, cache_control) if cache_control

    params
  end

  # Top-level cache_control places one breakpoint, on the last block, and a
  # request reads cache only where an earlier request placed one. A breakpoint
  # at the end of the system prompt, or without one at the end of the client
  # tools, lets a request with a new tail read the shared prefix. Reusing the
  # caller's value keeps both breakpoints on one ttl, as the API requires.
  # Deferred tools reject cache_control.
  #
  # @rbs system: Array[Hash[Symbol, untyped]]?
  # @rbs client_tools: Array[Hash[Symbol, untyped]]
  # @rbs cache_control: untyped
  # @rbs return: void
  def apply_prefix_cache_breakpoint(system, client_tools, cache_control)
    last_prefix_block = system&.last || client_tools.last
    last_prefix_block[:cache_control] = cache_control if last_prefix_block
  end

  # @rbs tags: Hash[String, untyped]
  # @rbs return: Hash[Symbol, untyped]?
  def request_metadata(tags)
    # The Messages API's only request-metadata field is metadata.user_id (opaque, no
    # PII); all other tags survive only on spans.
    user_id = tags["user_id"]
    { user_id: user_id } if user_id
  end

  # @rbs web_search: untyped
  # @rbs return: Hash[Symbol, untyped]
  def web_search_tool(web_search)
    tool = { type: WEB_SEARCH_TOOL_TYPE, name: "web_search" } #: Hash[Symbol, untyped]
    tool.merge!(web_search) if web_search.is_a?(Hash)
    tool
  end

  # @rbs structured_output: Riffer::Agent::StructuredOutput
  # @rbs return: Hash[Symbol, untyped]
  def structured_output_config(structured_output)
    # Strict schema makes optional fields nullable; otherwise Anthropic may
    # return empty strings or whitespace instead of null.
    {
      format: {
        type: "json_schema",
        schema: structured_output.json_schema(strict: true),
      },
    }
  end

  # @rbs messages: Array[Riffer::Messages::Base]
  # @rbs deferred_tools: Array[singleton(Riffer::Tool)]
  # @rbs return: Hash[Symbol, untyped]
  def partition_messages(messages, deferred_tools)
    deferred_names = deferred_tools.map(&:name)
    system_prompts = [] #: Array[Hash[Symbol, untyped]]
    conversation_messages = [] #: Array[Hash[Symbol, untyped]]

    messages.each do |message|
      case message
      when Riffer::Messages::System
        system_prompts << { type: "text", text: message.content }
      when Riffer::Messages::User
        if message.files.empty?
          conversation_messages << { role: "user", content: message.content }
        else
          content = [{ type: "text", text: message.content }]
          message.files.each { |file| content << convert_file_part(file) }
          conversation_messages << { role: "user", content: content }
        end
      when Riffer::Messages::Assistant
        conversation_messages << convert_assistant(message)
      when Riffer::Messages::Tool
        conversation_messages << {
          role: "user",
          content: [{
            type: "tool_result",
            tool_use_id: message.tool_call_id,
            content: tool_result_content(message, deferred_names),
          }],
        }
      end
    end

    {
      system: system_prompts.empty? ? nil : system_prompts,
      conversation: conversation_messages,
    }
  end

  # A load goes as tool_reference blocks alone, since the API rejects them mixed
  # with text. Only this request's deferred tools are referenced: the API rejects
  # a reference to a tool missing from +tools+, and a restored history may name
  # tools the agent no longer defers.
  #
  # @rbs message: Riffer::Messages::Tool
  # @rbs deferred_names: Array[String]
  # @rbs return: String | Array[Hash[Symbol, untyped]]
  def tool_result_content(message, deferred_names)
    names = message.loaded_tools.map(&:name) & deferred_names
    return message.content if names.empty?

    names.map { |name| { type: "tool_reference", tool_name: encode_tool_name(name) } }
  end

  # @rbs message: Riffer::Messages::Assistant
  # @rbs return: Hash[Symbol, untyped]
  def convert_assistant(message)
    { role: "assistant", content: message.parts.filter_map { |part| convert_part(part, message.model) } }
  end

  # @rbs part: Riffer::Messages::Assistant::TextPart
  #    | Riffer::Messages::Assistant::ReasoningPart
  #    | Riffer::Messages::Assistant::ToolCall
  #    | Riffer::Messages::Assistant::ServerToolPart
  # @rbs model: String?
  # @rbs return: Hash[Symbol, untyped]?
  def convert_part(part, model)
    case part
    when Riffer::Messages::Assistant::TextPart then convert_text_part(part)
    when Riffer::Messages::Assistant::ToolCall
      {
        type: "tool_use",
        id: part.call_id,
        name: encode_tool_name(part.name),
        input: parse_tool_arguments(part.arguments),
      }
    when Riffer::Messages::Assistant::ServerToolPart
      JSON.parse(part.data, symbolize_names: true) if part.format == REASONING_FORMAT
    when Riffer::Messages::Assistant::ReasoningPart
      case part.format
      when REASONING_FORMAT then convert_reasoning_part(part)
      when Riffer::Providers::AmazonBedrock::REASONING_FORMAT then convert_converse_reasoning_part(part, model)
      end
    end
  end

  # The API rejects text blocks that are empty or only whitespace.
  #
  # @rbs part: Riffer::Messages::Assistant::TextPart
  # @rbs return: Hash[Symbol, untyped]?
  def convert_text_part(part)
    return nil if part.text.strip.empty?

    data = part.data
    return JSON.parse(data, symbolize_names: true) if data && part.format == REASONING_FORMAT

    { type: "text", text: part.text }
  end

  # @rbs part: Riffer::Messages::Assistant::ReasoningPart
  # @rbs return: Hash[Symbol, untyped]
  def convert_reasoning_part(part)
    return { type: "redacted_thinking", data: part.data } if part.type == :encrypted

    { type: "thinking", thinking: part.text.to_s, signature: part.signature }
  end

  # Claude's signatures are the same in Converse and the Messages API. Other
  # Bedrock models return signed or encrypted reasoning under the same tag, and
  # the API rejects the whole request over it, so the turn must be Claude's.
  #
  # @rbs part: Riffer::Messages::Assistant::ReasoningPart
  # @rbs model: String?
  # @rbs return: Hash[Symbol, untyped]?
  def convert_converse_reasoning_part(part, model)
    return nil unless model && Riffer::Providers::AmazonBedrock::ANTHROPIC_MODEL_PATTERN.match?(model)

    # Converse returns the payload as bytes, which its adapter stores Base64-encoded.
    data = part.data
    return { type: "redacted_thinking", data: Base64.strict_decode64(data).force_encoding(Encoding::UTF_8) } if data

    convert_reasoning_part(part) unless part.signature.to_s.empty?
  end

  # @rbs file: Riffer::Messages::User::FilePart
  # @rbs return: Hash[Symbol, untyped]
  def convert_file_part(file)
    return { type: "document", source: text_source(file) } if file.text?

    type = file.image? ? "image" : "document"

    source = if !file.inline_data? && file_delivery(file) == :url
               { type: "url", url: file.url }
             else
               { type: "base64", media_type: file.media_type, data: file.data }
             end

    { type: type, source: source }
  end

  # Base64 document sources take only PDFs and text sources only text/plain,
  # so every text type goes as text/plain.
  #
  # @rbs file: Riffer::Messages::User::FilePart
  # @rbs return: Hash[Symbol, untyped]
  def text_source(file)
    text = file.data_bytes.to_s.dup.force_encoding(Encoding::UTF_8)
    raise Riffer::FileEncodingError, "Text file is not valid UTF-8" unless text.valid_encoding?

    { type: "text", media_type: "text/plain", data: text }
  end

  # @rbs tool: singleton(Riffer::Tool)
  # @rbs return: Hash[Symbol, untyped]
  def convert_tool(tool)
    {
      name: encode_tool_name(tool.name),
      description: tool.description,
      input_schema: tool.parameters_schema(strict: true),
    }
  end
end
