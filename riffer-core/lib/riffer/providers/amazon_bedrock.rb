# frozen_string_literal: true
# rbs_inline: enabled

require "base64"

class Riffer::Providers::AmazonBedrock < Riffer::Providers::Base
  # Bedrock ids are bare (+anthropic.claude-...+) or cross-region (+us.anthropic.claude-...+).
  ANTHROPIC_MODEL_PATTERN = /(?:^|\.)anthropic\./ #: Regexp

  FINISH_REASONS = {
    "end_turn" => :stop,
    "stop_sequence" => :stop,
    "max_tokens" => :length,
    "tool_use" => :tool_calls,
    "guardrail_intervened" => :content_filter,
    "content_filtered" => :content_filter,
    "malformed_model_output" => :malformed_output,
    "malformed_tool_use" => :malformed_output,
    "model_context_window_exceeded" => :context_window,
  }.freeze #: Hash[String, Symbol]

  # Only reasoning parts carrying this tag are replayed, so reasoning captured by
  # another adapter, whose signatures Converse cannot verify, never reaches the
  # request.
  REASONING_FORMAT = "bedrock-converse-v1" #: String

  # @rbs model: String?
  # @rbs return: singleton(Riffer::Skills::Adapter)
  def self.skills_adapter(model = nil)
    return Riffer::Skills::XmlAdapter if model && ANTHROPIC_MODEL_PATTERN.match?(model)

    Riffer::Skills::MarkdownAdapter
  end

  # @rbs return: String
  def self.semconv_provider_name
    "aws.bedrock"
  end

  # @rbs api_token: String?
  # @rbs region: String?
  # @rbs client: untyped
  # @rbs catalog: Riffer::Catalog?
  # @rbs return: void
  def initialize(api_token: nil, region: nil, client: nil, catalog: nil)
    super(client: client, catalog: catalog)
    @constructor_settings = string_settings(api_token: api_token, region: region)
    depends_on "aws-sdk-bedrockruntime"
  end

  # @rbs file: Riffer::Messages::User::FilePart
  # @rbs return: Symbol
  def file_delivery(file)
    file.url&.start_with?("s3://") ? :url : :bytes
  end

  private

  # @rbs return: Riffer::Config::AmazonBedrock
  def config_section
    Riffer.config.amazon_bedrock
  end

  # @rbs return: untyped
  def build_client
    api_token = resolve_setting(:api_token)
    # Compacted out when unset: the AWS SDK resolves +AWS_REGION+ and the shared
    # config only for a missing argument, and raises
    # +Aws::Errors::MissingRegionError+ on an explicit nil.
    region = resolve_setting(:region)

    if api_token && !api_token.empty?
      Aws::BedrockRuntime::Client.new(**{
        region: region,
        token_provider: Aws::StaticTokenProvider.new(api_token),
        auth_scheme_preference: ["httpBearerAuth"],
      }.compact)
    else
      Aws::BedrockRuntime::Client.new(**{ region: region }.compact)
    end
  end

  # Claude's fields, since application inference profile ARNs hide the model
  # family; other families need a catalog entry.
  #
  # @rbs level: Symbol
  # @rbs return: Hash[Symbol, untyped]
  def default_reasoning_options(level)
    fields =
      if level == :off
        { thinking: { type: "disabled" } }
      else
        { thinking: { type: "adaptive" }, output_config: { effort: level.to_s } }
      end
    { additional_model_request_fields: fields }
  end

  # @rbs request: Riffer::Providers::Request
  # @rbs return: Hash[Symbol, untyped]
  def build_request_params(request)
    options = request.options
    reject_native_deferred_tools!(options)
    partitioned_messages = partition_messages(request.messages)
    tools = options[:tools]
    structured_output = options[:structured_output]
    cache_control = options[:cache_control]
    tags = options[:tags] || {}

    params = {
      model_id: request.model,
      system: partitioned_messages[:system],
      messages: partitioned_messages[:conversation],
      **options.except(:tools, :deferred_tools, :structured_output, :cache_control, :tags),
    } #: Hash[Symbol, untyped]

    # Converse has no dedicated end-user field, so every tag (including the
    # reserved user_id) rides along in requestMetadata; a tag wins over a
    # model_options request_metadata key.
    params[:request_metadata] = (params[:request_metadata] || {}).merge(tags) unless tags.empty?

    if tools && !tools.empty?
      params[:tool_config] = {
        tools: tools.map { |t| convert_tool_to_bedrock_format(t) },
      }
    end

    if structured_output
      # Strict makes optional fields nullable; otherwise Bedrock may return
      # string literals like ": null," for optional fields with no value.
      params[:output_config] = {
        text_format: {
          type: "json_schema",
          structure: {
            json_schema: {
              schema: structured_output.json_schema(strict: true).to_json,
              name: "response",
            },
          },
        },
      }
    end

    apply_cache_point(params, cache_control) if cache_control

    params
  end

  # @rbs params: Hash[Symbol, untyped]
  # @rbs cache_control: untyped
  # @rbs return: void
  def apply_cache_point(params, cache_control)
    # Converse treats +tools -> system -> messages+ as one prefix and looks back
    # from a +cachePoint+ for the longest cached run, so the point on the final
    # message reuses the previous step's cache wherever that point sat. Mixed
    # ttls must be ordered 1h before 5m, so both points share one.
    cache_point = { cache_point: build_cache_point(cache_control) }
    system = params[:system]
    tools = params.dig(:tool_config, :tools)
    last_message = params[:messages].last

    if system && !system.empty?
      system << cache_point
    elsif tools && !tools.empty?
      tools << cache_point
    end

    last_message[:content] << cache_point if last_message
  end

  # @rbs cache_control: untyped
  # @rbs return: Hash[Symbol, untyped]
  def build_cache_point(cache_control)
    point = { type: "default" } #: Hash[Symbol, untyped]
    ttl = cache_control[:ttl] if cache_control.is_a?(Hash)
    point[:ttl] = ttl if ttl
    point
  end

  # @rbs params: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: untyped
  def execute_generate(params, request:)
    client.converse(**params)
  end

  # @rbs response: untyped
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Riffer::Providers::TokenUsage?
  def extract_token_usage(response, request:)
    typed_response = response #: Aws::BedrockRuntime::Client::_ConverseResponseSuccess
    build_token_usage(typed_response.usage, request)
  end

  # @rbs usage: untyped
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Riffer::Providers::TokenUsage
  def build_token_usage(usage, request)
    cache_write = usage.cache_write_input_tokens
    cache_read = usage.cache_read_input_tokens

    apply_pricing(
      Riffer::Providers::TokenUsage.new(
        # Converse's +input_tokens+ excludes the cache buckets; TokenUsage's includes them.
        input_tokens: usage.input_tokens + (cache_write || 0) + (cache_read || 0),
        output_tokens: usage.output_tokens,
        cache_write_tokens: cache_write,
        cache_read_tokens: cache_read,
      ),
      request.model,
    )
  end

  # @rbs response: untyped
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Riffer::Providers::FinishReason?
  def extract_finish_reason(response, request:)
    typed_response = response #: Aws::BedrockRuntime::Client::_ConverseResponseSuccess
    build_finish_reason(typed_response.stop_reason)
  end

  # @rbs stop_reason: untyped
  # @rbs return: Riffer::Providers::FinishReason?
  def build_finish_reason(stop_reason)
    return nil unless stop_reason

    raw = stop_reason.to_s
    Riffer::Providers::FinishReason.new(reason: FINISH_REASONS.fetch(raw, :other), raw: raw)
  end

  # Claude signs each reasoning block over every block before it in the turn, so
  # the blocks go back in the order they came.
  #
  # @rbs response: untyped
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Array[Riffer::Messages::Assistant::TextPart
  #    | Riffer::Messages::Assistant::ReasoningPart
  #    | Riffer::Messages::Assistant::ToolCall
  #    | Riffer::Messages::Assistant::ServerToolPart]
  def extract_parts(response, request:)
    typed_response = response #: Aws::BedrockRuntime::Client::_ConverseResponseSuccess
    content_blocks = typed_response.output&.message&.content || []

    content_blocks.filter_map do |block|
      case block
      when Aws::BedrockRuntime::Types::ContentBlock::Text
        Riffer::Messages::Assistant::TextPart.new(block.text)
      when Aws::BedrockRuntime::Types::ContentBlock::ToolUse
        Riffer::Messages::Assistant::ToolCall.new(
          call_id: block.tool_use.tool_use_id,
          name: decode_tool_name(block.tool_use.name, tools: decodable_tools(request)),
          arguments: block.tool_use.input.to_json,
        )
      when Aws::BedrockRuntime::Types::ContentBlock::ReasoningContent
        extract_reasoning_part(block.reasoning_content)
      end
    end
  end

  # @rbs reasoning: untyped
  # @rbs return: Riffer::Messages::Assistant::ReasoningPart?
  def extract_reasoning_part(reasoning)
    typed_reasoning = reasoning #: Aws::BedrockRuntime::Types::ReasoningContentBlock
    case typed_reasoning
    when Aws::BedrockRuntime::Types::ReasoningContentBlock::RedactedContent
      build_reasoning_part(redacted_content: typed_reasoning.redacted_content)
    when Aws::BedrockRuntime::Types::ReasoningContentBlock::ReasoningText
      reasoning_text = typed_reasoning.reasoning_text
      build_reasoning_part(text: reasoning_text.text, signature: reasoning_text.signature)
    end
  end

  # +redacted_content+ is raw bytes; it is stored Base64-encoded so the part
  # survives JSON persistence.
  #
  # @rbs text: String?
  # @rbs signature: String?
  # @rbs redacted_content: String?
  # @rbs return: Riffer::Messages::Assistant::ReasoningPart
  def build_reasoning_part(text: nil, signature: nil, redacted_content: nil)
    if redacted_content
      Riffer::Messages::Assistant::ReasoningPart.new(
        type: :encrypted,
        data: Base64.strict_encode64(redacted_content),
        format: REASONING_FORMAT,
      )
    else
      Riffer::Messages::Assistant::ReasoningPart.new(
        type: :text,
        text: text,
        signature: signature,
        format: REASONING_FORMAT,
      )
    end
  end

  # @rbs params: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs request: Riffer::Providers::Request
  # @rbs return: void
  def execute_stream(params, yielder, request:)
    current_state = {
      text: nil,
      tool_call: nil,
      reasoning: nil,
    } #: Hash[Symbol, untyped]

    stream_completed = false

    client.converse_stream(**params) do |stream|
      stream.on_event do |event|
        case event
        when Aws::BedrockRuntime::Types::ContentBlockStartEvent
          handle_content_block_start_tool_use(event, state: current_state, request: request) if event.start&.tool_use
        when Aws::BedrockRuntime::Types::ContentBlockDeltaEvent
          handle_content_block_delta_text_delta(event, state: current_state, yielder: yielder) if event.delta&.text
          handle_content_block_delta_tool_use(event, state: current_state, yielder: yielder) if event.delta&.tool_use
          handle_reasoning_delta(event, state: current_state, yielder: yielder) if event.delta&.reasoning_content
        when Aws::BedrockRuntime::Types::ContentBlockStopEvent
          handle_content_block_stop_tool_use(event, state: current_state, yielder: yielder) if current_state[:tool_call]
          handle_reasoning_stop(event, state: current_state, yielder: yielder) if current_state[:reasoning]
        when Aws::BedrockRuntime::Types::MessageStopEvent
          stream_completed = true
          yielder << Riffer::StreamEvents::TextDone.new(current_state[:text]) if current_state[:text]
          yield_finish_reason(yielder, build_finish_reason(event.stop_reason))
        when Aws::BedrockRuntime::Types::ConverseStreamMetadataEvent
          handle_metadata_usage(event, yielder: yielder, request: request) if event.usage
        when Aws::Errors::EventError
          # The SDK hands an event-stream +:message-type: error+ frame to this
          # block as an EventError event rather than raising it.
          raise_stream_event_error!(event)
        else
          raise_if_stream_exception!(event)
        end
      end
    end

    return if stream_completed

    raise Riffer::IncompleteStreamError, "Bedrock ConverseStream ended without a messageStop event"
  end

  # @rbs event: untyped
  # @rbs return: void
  def raise_stream_event_error!(event)
    # The SDK's own +#message+ is just the class name.
    details = [event.error_code, event.error_message].compact.join(": ")
    details = "Bedrock ConverseStream error event" if details.empty?

    raise event.exception(details)
  end

  # @rbs event: untyped
  # @rbs return: void
  def raise_if_stream_exception!(event)
    # ConverseStream delivers API errors on the same channel as content.
    # Unconsumed non-exception events (including the SDK's +:unknown_event+
    # struct) are ignored for forward compatibility.
    klass_name = event.class.name&.split("::")&.last
    return unless klass_name&.end_with?("Exception")

    error_klass = Aws::BedrockRuntime::Errors.const_get(klass_name)
    context = Seahorse::Client::RequestContext.new(operation_name: :converse_stream)
    raise error_klass.new(context, event.message, event)
  end

  # @rbs event: untyped
  # @rbs state: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: void
  def handle_content_block_start_tool_use(event, state:, request:)
    typed_event = event #: Aws::BedrockRuntime::Types::ContentBlockStartEvent
    state[:tool_call] = {
      id: typed_event.start.tool_use.tool_use_id,
      name: decode_tool_name(typed_event.start.tool_use.name, tools: decodable_tools(request)),
      arguments: +"",
    }
  end

  # @rbs event: untyped
  # @rbs state: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs return: void
  def handle_content_block_delta_text_delta(event, state:, yielder:)
    typed_event = event #: Aws::BedrockRuntime::Types::ContentBlockDeltaEvent
    delta_text = typed_event.delta.text
    # << avoids += copying the whole buffer per delta (O(n^2)); safe because
    # nothing reads the buffer before message stop hands it to TextDone.
    state[:text] ||= +""
    state[:text] << delta_text
    yielder << Riffer::StreamEvents::TextDelta.new(delta_text)
  end

  # @rbs event: untyped
  # @rbs state: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs return: void
  def handle_content_block_delta_tool_use(event, state:, yielder:)
    typed_event = event #: Aws::BedrockRuntime::Types::ContentBlockDeltaEvent
    input_delta = typed_event.delta.tool_use.input

    state[:tool_call][:arguments] << input_delta

    yielder << Riffer::StreamEvents::ToolCallDelta.new(
      item_id: state[:tool_call][:id],
      name: state[:tool_call][:name],
      arguments_delta: input_delta,
    )
  end

  # A reasoning block streams its text in pieces, then its signature (or its
  # redacted bytes) in a delta of its own.
  #
  # @rbs event: untyped
  # @rbs state: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs return: void
  def handle_reasoning_delta(event, state:, yielder:)
    typed_event = event #: Aws::BedrockRuntime::Types::ContentBlockDeltaEvent
    delta = typed_event.delta.reasoning_content
    reasoning = state[:reasoning] ||= { text: +"" }

    reasoning[:text] << delta.text if delta.text
    reasoning[:signature] = delta.signature if delta.signature
    (reasoning[:redacted_content] ||= +"") << delta.redacted_content if delta.redacted_content

    yielder << Riffer::StreamEvents::ReasoningDelta.new(delta.text) unless delta.text.nil? || delta.text.empty?
  end

  # @rbs (untyped _event, state: Hash[Symbol, untyped], yielder: Riffer::Providers::_EventSink) -> void
  def handle_reasoning_stop(_event, state:, yielder:)
    yielder << Riffer::StreamEvents::ReasoningDone.new(build_reasoning_part(**state[:reasoning]))
    state[:reasoning] = nil
  end

  # @rbs (untyped _event, state: Hash[Symbol, untyped], yielder: Riffer::Providers::_EventSink) -> void
  def handle_content_block_stop_tool_use(_event, state:, yielder:)
    tool_call = state[:tool_call]
    yielder << Riffer::StreamEvents::ToolCallDone.new(
      item_id: tool_call[:id],
      call_id: tool_call[:id],
      name: tool_call[:name],
      # Converse streams no input delta for a call without arguments.
      arguments: tool_call[:arguments].empty? ? "{}" : tool_call[:arguments],
    )
    state[:tool_call] = nil
  end

  # @rbs event: untyped
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs request: Riffer::Providers::Request
  # @rbs return: void
  def handle_metadata_usage(event, yielder:, request:)
    typed_event = event #: Aws::BedrockRuntime::Types::ConverseStreamMetadataEvent
    yielder << Riffer::StreamEvents::TokenUsageDone.new(token_usage: build_token_usage(typed_event.usage, request))
  end

  # @rbs messages: Array[Riffer::Messages::Base]
  # @rbs return: Hash[Symbol, untyped]
  def partition_messages(messages)
    system_prompts = [] #: Array[Hash[Symbol, untyped]]
    conversation_messages = [] #: Array[Hash[Symbol, untyped]]
    document_names = [] #: Array[String]

    messages.each do |message|
      case message
      when Riffer::Messages::System
        system_prompts << { text: message.content }
      when Riffer::Messages::User
        # Files go before the text: Converse rejects a cachePoint straight
        # after a file block, and apply_cache_point appends one to this message.
        content = message.files.map { |file| convert_file_part_to_bedrock_format(file, document_names) }
        content << { text: message.content }
        conversation_messages << { role: "user", content: content }
      when Riffer::Messages::Assistant
        conversation_messages << convert_assistant_to_bedrock_format(message)
      when Riffer::Messages::Tool
        append_tool_result(conversation_messages, message)
      end
    end

    {
      system: system_prompts,
      conversation: conversation_messages,
    }
  end

  # @rbs message: Riffer::Messages::Assistant
  # @rbs return: Hash[Symbol, untyped]
  def convert_assistant_to_bedrock_format(message)
    { role: "assistant", content: message.parts.filter_map { |part| convert_part_to_bedrock_format(part) } }
  end

  # @rbs part: Riffer::Messages::Assistant::TextPart
  #    | Riffer::Messages::Assistant::ReasoningPart
  #    | Riffer::Messages::Assistant::ToolCall
  #    | Riffer::Messages::Assistant::ServerToolPart
  # @rbs return: Hash[Symbol, untyped]?
  def convert_part_to_bedrock_format(part)
    case part
    when Riffer::Messages::Assistant::TextPart
      # Converse rejects empty text blocks.
      { text: part.text } unless part.text.empty?
    when Riffer::Messages::Assistant::ToolCall
      {
        tool_use: {
          tool_use_id: part.call_id,
          name: replayable_tool_name(part.name),
          input: parse_tool_arguments(part.arguments),
        },
      }
    when Riffer::Messages::Assistant::ReasoningPart
      convert_reasoning_part_to_bedrock_format(part) if part.format == REASONING_FORMAT
    end
  end

  VALID_TOOL_NAME = /\A[a-zA-Z0-9_-]{1,64}\z/ #: Regexp
  INVALID_TOOL_NAME_PLACEHOLDER = "invalid_tool_name" #: String
  private_constant :VALID_TOOL_NAME, :INVALID_TOOL_NAME_PLACEHOLDER

  # Bedrock validates toolUse names in replayed history, so a name the model made up
  # would fail every later request. The toolResult pairs by id, so the placeholder loses nothing.
  # Stripping characters instead could produce a real tool's name.
  #
  # @rbs name: String
  # @rbs return: String
  def replayable_tool_name(name)
    encoded = encode_tool_name(name)
    VALID_TOOL_NAME.match?(encoded) ? encoded : INVALID_TOOL_NAME_PLACEHOLDER
  end

  # @rbs part: Riffer::Messages::Assistant::ReasoningPart
  # @rbs return: Hash[Symbol, untyped]
  def convert_reasoning_part_to_bedrock_format(part)
    data = part.data
    return { reasoning_content: { redacted_content: Base64.strict_decode64(data) } } if data

    { reasoning_content: { reasoning_text: { text: part.text.to_s, signature: part.signature }.compact } }
  end

  # @rbs conversation_messages: Array[Hash[Symbol, untyped]]
  # @rbs message: Riffer::Messages::Tool
  # @rbs return: void
  def append_tool_result(conversation_messages, message)
    tool_result = {
      tool_result: {
        tool_use_id: message.tool_call_id,
        content: [{ text: message.content }],
      },
    }

    prev = conversation_messages.last
    if prev && prev[:role] == "user" && prev[:content]&.first&.key?(:tool_result)
      prev[:content] << tool_result
    else
      conversation_messages << { role: "user", content: [tool_result] }
    end
  end

  # +document_names+ collects the names already used in the request, which
  # Converse requires to be unique across every message.
  #
  # @rbs file: Riffer::Messages::User::FilePart
  # @rbs document_names: Array[String]
  # @rbs return: Hash[Symbol, untyped]
  def convert_file_part_to_bedrock_format(file, document_names)
    format = bedrock_format(file.media_type)

    source = file.data_bytes ? { bytes: file.data_bytes } : { s3_location: { uri: file.url } }

    if file.image?
      { image: { format: format, source: source } }
    else
      { document: { format: format, name: document_name(file.filename, document_names), source: source } }
    end
  end

  DOCUMENT_NAME_LIMIT = 200 #: Integer
  private_constant :DOCUMENT_NAME_LIMIT

  # Converse allows only alphanumerics, single whitespace, hyphens, parentheses
  # and square brackets in a document name, up to 200 characters, so
  # +invoice.pdf+ is sent as +invoice+ and a repeated name gets a counter:
  # +invoice (2)+.
  #
  # @rbs filename: String?
  # @rbs document_names: Array[String]
  # @rbs return: String
  def document_name(filename, document_names)
    filename = filename.to_s
    base = File.basename(filename, File.extname(filename)).
      gsub(/[^A-Za-z0-9\s\-()\[\]]+/, "-").
      gsub(/\s+/, " ").
      gsub(/\A[\s-]+|[\s-]+\z/, "")
    base = "document" if base.empty?

    head = base[0, DOCUMENT_NAME_LIMIT] #: String
    name = head.rstrip
    count = 1
    while document_names.include?(name)
      suffix = " (#{count += 1})"
      head = base[0, DOCUMENT_NAME_LIMIT - suffix.length] #: String
      name = "#{head.rstrip}#{suffix}"
    end
    document_names << name
    name
  end

  BEDROCK_FORMAT_MAP = {
    "image/jpeg" => "jpeg",
    "image/png" => "png",
    "image/gif" => "gif",
    "image/webp" => "webp",
    "application/pdf" => "pdf",
    "text/plain" => "txt",
    "text/csv" => "csv",
    "text/html" => "html",
  }.freeze #: Hash[String, String]
  private_constant :BEDROCK_FORMAT_MAP

  # @rbs media_type: String
  # @rbs return: String
  def bedrock_format(media_type)
    BEDROCK_FORMAT_MAP.fetch(media_type)
  end

  # @rbs tool: singleton(Riffer::Tool)
  # @rbs return: Hash[Symbol, untyped]
  def convert_tool_to_bedrock_format(tool)
    {
      tool_spec: {
        name: encode_tool_name(tool.name),
        description: tool.description,
        input_schema: {
          json: tool.parameters_schema(strict: true),
        },
      },
    }
  end
end
