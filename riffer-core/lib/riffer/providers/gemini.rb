# frozen_string_literal: true
# rbs_inline: enabled

require "digest"
require "json"
require "securerandom"

class Riffer::Providers::Gemini < Riffer::Providers::Base
  VALID_MODEL_PATTERN = /\A[a-zA-Z0-9._-]+\z/ #: Regexp

  REASONING_FORMAT = "gemini-generate-content-v1" #: String

  GEMINI_CALL_ID_PATTERN = /\Agemini_call_\h{24}_(.+)\z/ #: Regexp

  WEB_SEARCH_TOOL_TYPE = "GOOGLE_SEARCH_WEB" #: String

  # Gemini's documented stand-in for a function call it didn't sign, such as
  # one another provider made. Without a signature it rejects the call.
  PLACEHOLDER_SIGNATURE = "skip_thought_signature_validator" #: String

  FINISH_REASONS = {
    "STOP" => :stop,
    "MAX_TOKENS" => :length,
    "SAFETY" => :content_filter,
    "RECITATION" => :content_filter,
    "BLOCKLIST" => :content_filter,
    "PROHIBITED_CONTENT" => :content_filter,
    "SPII" => :content_filter,
    "IMAGE_SAFETY" => :content_filter,
    "IMAGE_PROHIBITED_CONTENT" => :content_filter,
    "IMAGE_RECITATION" => :content_filter,
    "LANGUAGE" => :content_filter,
    "MALFORMED_FUNCTION_CALL" => :malformed_output,
    "UNEXPECTED_TOOL_CALL" => :malformed_output,
    "NO_IMAGE" => :error,
    "TOO_MANY_TOOL_CALLS" => :other,
    "OTHER" => :other,
    "IMAGE_OTHER" => :other,
    "FINISH_REASON_UNSPECIFIED" => :other,
  }.freeze #: Hash[String, Symbol]

  # @rbs return: String
  def self.semconv_provider_name
    "gcp.gemini"
  end

  # @rbs api_key: String?
  # @rbs base_url: String?
  # @rbs client: untyped
  # @rbs catalog: Riffer::Catalog?
  # @rbs return: void
  def initialize(api_key: nil, base_url: nil, client: nil, catalog: nil)
    super(client: client, catalog: catalog)
    @constructor_settings = string_settings(api_key: api_key, base_url: base_url)
  end

  # @rbs (Riffer::Messages::User::FilePart _file) -> Symbol
  def file_delivery(_file)
    :base64
  end

  private

  # @rbs return: Riffer::Config::Gemini
  def config_section
    Riffer.config.gemini
  end

  # @rbs return: untyped
  def build_client
    api_key = resolve_setting(:api_key, env: "GEMINI_API_KEY")
    unless api_key
      raise Riffer::ArgumentError,
            "Gemini requires an API key: pass api_key:, or set config.gemini.api_key or GEMINI_API_KEY"
    end

    Riffer::Providers::Gemini::Client.new(
      api_key: api_key,
      base_url: resolve_setting(:base_url) || Riffer::Providers::Gemini::Client::DEFAULT_BASE_URL,
    )
  end

  # @rbs level: Symbol
  # @rbs return: Hash[Symbol, untyped]
  def default_reasoning_options(level)
    { thinkingConfig: { thinkingLevel: level.to_s } }
  end

  # @rbs request: Riffer::Providers::Request
  # @rbs return: Hash[Symbol, untyped]
  def build_request_params(request)
    options = request.options
    reject_native_deferred_tools!(options)
    partitioned = partition_messages(request.messages)
    tools = options[:tools]
    structured_output = options[:structured_output]
    web_search = options[:web_search]

    params = {
      model: request.model,
      contents: partitioned[:contents],
    } #: Hash[Symbol, untyped]

    params[:systemInstruction] = partitioned[:system_instruction] if partitioned[:system_instruction]

    gemini_tools = [] #: Array[Hash[Symbol, untyped]]
    if tools && !tools.empty?
      gemini_tools << { functionDeclarations: tools.map { |t| convert_tool_to_gemini_format(t) } }
    end
    gemini_tools << web_search_tool(web_search) if web_search
    params[:tools] = gemini_tools unless gemini_tools.empty?

    # The Developer API rejects Google Search next to function declarations
    # unless it also returns the search as toolCall/toolResponse parts. Those
    # parts carry the queries mid-stream, so it is on whenever search is.
    params[:toolConfig] = { includeServerSideToolInvocations: true } if web_search

    # The Gemini Developer API has no request labels field and rejects unknown
    # body fields, so :tags reach observability only.
    generation_config = options.except(:tools, :deferred_tools, :structured_output, :web_search, :tags)

    # Strict, so an optional field is nullable and the model can leave it
    # empty instead of making a value up.
    schema = structured_output&.json_schema(strict: true)
    generation_config.merge!(structured_output_config(schema)) if schema

    params[:generationConfig] = generation_config unless generation_config.empty?

    params
  end

  # @rbs web_search: true | Hash[Symbol, untyped]
  # @rbs return: Hash[Symbol, untyped]
  def web_search_tool(web_search)
    { googleSearch: web_search.is_a?(Hash) ? web_search : {} }
  end

  # gemini-2.x models on the Developer API silently ignore responseFormat and
  # return prose; structured output needs gemini-3 or later.
  #
  # @rbs json_schema: Hash[Symbol, untyped]
  # @rbs return: Hash[Symbol, untyped]
  def structured_output_config(json_schema)
    { responseFormat: { text: { mimeType: "APPLICATION_JSON", schema: json_schema } } }
  end

  # @rbs params: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Hash[Symbol, untyped]
  def execute_generate(params, request:)
    model = params[:model]
    body = params.except(:model)
    client.post(api_path(model, "generateContent"), body)
  end

  # @rbs response: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: String
  def extract_content(response, request:)
    parts = response.dig(:candidates, 0, :content, :parts)
    return "" unless parts

    parts.filter_map { |part| part[:text] }.join
  end

  # @rbs response: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Array[Riffer::Messages::Assistant::ToolCall]
  def extract_tool_calls(response, request:)
    parts = response.dig(:candidates, 0, :content, :parts)
    return [] unless parts

    parts.filter_map do |part|
      next unless part[:functionCall]

      fc = part[:functionCall]
      Riffer::Messages::Assistant::ToolCall.new(
        call_id: tool_call_id(part),
        name: decode_tool_name(fc[:name], tools: decodable_tools(request)),
        arguments: encode_tool_arguments(fc[:args]),
      )
    end
  end

  # @rbs response: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Array[Riffer::Messages::Assistant::ReasoningPart]
  def extract_reasoning(response, request:)
    parts = response.dig(:candidates, 0, :content, :parts)
    return [] unless parts

    parts.filter_map { |part| build_signature_part(part) }
  end

  # Gemini 3 needs each thoughtSignature back on the part it came on, and
  # rejects a function call in the current turn that lost it. The reasoning
  # part's id names the tool call it belongs to; nil means the text.
  #
  # @rbs part: Hash[Symbol, untyped]
  # @rbs return: Riffer::Messages::Assistant::ReasoningPart?
  def build_signature_part(part)
    signature = part[:thoughtSignature]
    return unless signature
    # Search toolCall/toolResponse parts aren't replayed, so neither are their
    # signatures. Without them in the history Gemini searches again.
    return if part[:toolCall] || part[:toolResponse]

    Riffer::Messages::Assistant::ReasoningPart.new(
      type: :encrypted,
      data: signature,
      id: part[:functionCall] ? tool_call_id(part) : nil,
      format: reasoning_format,
    )
  end

  # Distinct from GoogleCloud's: the Developer API and Agent Platform each
  # reject the other's signatures.
  #
  # @rbs return: String
  def reasoning_format
    REASONING_FORMAT
  end

  # Gemini's own call ids are too short to stay unique across a session, so
  # riffer makes its own and appends Gemini's, which gemini_call_id reads back
  # on replay. A signed call's id comes from its signature, so
  # extract_tool_calls and extract_reasoning agree on it.
  #
  # @rbs part: Hash[Symbol, untyped]
  # @rbs return: String
  def tool_call_id(part)
    signature = part[:thoughtSignature]
    suffix = signature ? Digest::SHA256.hexdigest(signature)[0, 24] : SecureRandom.hex(12)
    gemini_id = part.dig(:functionCall, :id)
    gemini_id ? "gemini_call_#{suffix}_#{gemini_id}" : "gemini_call_#{suffix}"
  end

  # Gemini matches each functionResponse to its functionCall by this id, which
  # parallel calls to the same function need.
  #
  # @rbs call_id: String
  # @rbs return: String?
  def gemini_call_id(call_id)
    call_id[GEMINI_CALL_ID_PATTERN, 1]
  end

  # @rbs response: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Riffer::Providers::TokenUsage?
  def extract_token_usage(response, request:)
    usage = response[:usageMetadata]
    return nil unless usage

    build_token_usage(usage, request)
  end

  # @rbs response: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Riffer::Providers::FinishReason?
  def extract_finish_reason(response, request:)
    parts = response.dig(:candidates, 0, :content, :parts)
    has_function_call = parts&.any? { |part| part[:functionCall] } || false
    build_finish_reason(response.dig(:candidates, 0, :finishReason), tool_calls: has_function_call)
  end

  # @rbs response: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: String?
  def extract_model(response, request:)
    response[:modelVersion]
  end

  # @rbs raw_reason: String?
  # @rbs tool_calls: bool
  # @rbs return: Riffer::Providers::FinishReason?
  def build_finish_reason(raw_reason, tool_calls:)
    return nil unless raw_reason

    raw = raw_reason.to_s
    reason = FINISH_REASONS.fetch(raw, :other)
    # Gemini reports STOP even when the candidate carries functionCall parts.
    reason = :tool_calls if reason == :stop && tool_calls
    Riffer::Providers::FinishReason.new(reason: reason, raw: raw)
  end

  # @rbs usage: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Riffer::Providers::TokenUsage
  def build_token_usage(usage, request)
    apply_pricing(
      Riffer::Providers::TokenUsage.new(
        input_tokens: usage[:promptTokenCount] || 0,
        # Gemini reports thinking tokens outside candidatesTokenCount.
        output_tokens: (usage[:candidatesTokenCount] || 0) + (usage[:thoughtsTokenCount] || 0),
        cache_read_tokens: usage[:cachedContentTokenCount],
      ),
      request.model,
    )
  end

  # @rbs params: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs request: Riffer::Providers::Request
  # @rbs return: void
  def execute_stream(params, yielder, request:)
    model = params[:model]
    body = params.except(:model)

    full_text = +""
    raw_finish_reason = nil #: String?
    block_reason = nil #: String?
    usage = nil #: Hash[Symbol, untyped]?
    model_version = nil #: String?
    saw_function_call = false
    decoder = Riffer::Wire::SSE.new

    process_data = lambda do |data|
      return if data.empty?

      parsed = JSON.parse(data, symbolize_names: true)
      parts = parsed.dig(:candidates, 0, :content, :parts)

      parts&.each do |part|
        if part[:text]
          full_text << part[:text]
          yielder << Riffer::StreamEvents::TextDelta.new(part[:text])
        elsif part[:functionCall]
          fc = part[:functionCall]
          saw_function_call = true
          call_id = tool_call_id(part)
          arguments = encode_tool_arguments(fc[:args])
          yielder << Riffer::StreamEvents::ToolCallDone.new(
            item_id: call_id,
            call_id: call_id,
            name: decode_tool_name(fc[:name], tools: decodable_tools(request)),
            arguments: arguments,
          )
        elsif part[:toolCall]
          yield_web_search_queries(part[:toolCall], yielder)
        elsif part.dig(:toolResponse, :toolType) == WEB_SEARCH_TOOL_TYPE
          yielder << Riffer::StreamEvents::WebSearchStatus.new("completed")
        end

        signature_part = build_signature_part(part)
        yielder << Riffer::StreamEvents::ReasoningDone.new(signature_part) if signature_part
      end

      grounding = parsed.dig(:candidates, 0, :groundingMetadata)
      yield_web_search_done(grounding, yielder) if grounding

      raw_finish_reason = parsed.dig(:candidates, 0, :finishReason) || raw_finish_reason
      # A blocked prompt gets no candidates, so no finishReason either.
      block_reason = parsed.dig(:promptFeedback, :blockReason) || block_reason

      # Every chunk repeats the running totals; the last one holds the final count.
      usage = parsed[:usageMetadata] || usage
      model_version = extract_model(parsed, request: request) || model_version
    end

    path = "#{api_path(model, 'streamGenerateContent')}?alt=sse"
    client.post_stream(path, body) { |chunk| decoder.feed(chunk) { |data, _event| process_data.call(data) } }

    unless raw_finish_reason || block_reason
      raise Riffer::IncompleteStreamError, "Gemini stream ended without a finishReason"
    end

    yielder << Riffer::StreamEvents::TextDone.new(full_text) unless full_text.empty?
    yielder << Riffer::StreamEvents::TokenUsageDone.new(token_usage: build_token_usage(usage, request)) if usage
    yield_finish_reason(yielder, build_finish_reason(raw_finish_reason, tool_calls: saw_function_call),
                        model: model_version,)
  end

  # @rbs tool_call: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs return: void
  def yield_web_search_queries(tool_call, yielder)
    return unless tool_call[:toolType] == WEB_SEARCH_TOOL_TYPE

    queries = tool_call.dig(:args, :queries) || [] #: Array[String]
    queries.each do |query|
      yielder << Riffer::StreamEvents::WebSearchStatus.new("searching", query: query)
    end
  end

  # Gemini reports every query and source of the turn together, without saying
  # which query found which source, so they become one WebSearchDone.
  #
  # @rbs grounding: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs return: void
  def yield_web_search_done(grounding, yielder)
    queries = grounding[:webSearchQueries] || []
    return if queries.empty?

    chunks = grounding[:groundingChunks] || [] #: Array[Hash[Symbol, untyped]]
    sources = chunks.filter_map do |chunk|
      web = chunk[:web]
      { title: web[:title], url: web[:uri] } if web
    end
    yielder << Riffer::StreamEvents::WebSearchDone.new(queries.join(", "), sources: sources)
  end

  # @rbs messages: Array[Riffer::Messages::Base]
  # @rbs return: Hash[Symbol, untyped]
  def partition_messages(messages)
    system_parts = [] #: Array[Hash[Symbol, untyped]]
    contents = [] #: Array[Hash[Symbol, untyped]]

    messages.each do |message|
      case message
      when Riffer::Messages::System
        system_parts << { text: message.content }
      when Riffer::Messages::User
        if message.files.empty?
          contents << { role: "user", parts: [{ text: message.content }] }
        else
          parts = [{ text: message.content }]
          message.files.each { |file| parts << convert_file_part_to_gemini_format(file) }
          contents << { role: "user", parts: parts }
        end
      when Riffer::Messages::Assistant
        contents << convert_assistant_to_gemini_format(message)
      when Riffer::Messages::Tool
        append_tool_result(contents, message)
      end
    end

    result = { contents: contents } #: Hash[Symbol, untyped]
    result[:system_instruction] = { parts: system_parts } unless system_parts.empty?
    result
  end

  # Gemini needs every result for one call turn in a single content, one part each.
  #
  # @rbs contents: Array[Hash[Symbol, untyped]]
  # @rbs message: Riffer::Messages::Tool
  # @rbs return: void
  def append_tool_result(contents, message)
    part = {
      functionResponse: {
        id: gemini_call_id(message.tool_call_id),
        name: encode_tool_name(message.name),
        response: { result: message.content },
      }.compact,
    }

    prev = contents.last
    if prev && prev[:role] == "user" && prev[:parts].first&.key?(:functionResponse)
      prev[:parts] << part
    else
      contents << { role: "user", parts: [part] }
    end
  end

  # @rbs message: Riffer::Messages::Assistant
  # @rbs return: Hash[Symbol, untyped]
  def convert_assistant_to_gemini_format(message)
    signature_parts = message.reasoning.select { |part| part.format == reasoning_format }
    text_signature = signature_parts.find { |part| part.id.nil? }&.data
    call_signatures = signature_parts.select(&:id).to_h { |part| [part.id, part.data] }

    parts = [] #: Array[Hash[Symbol, untyped]]
    if message.content && !message.content.empty?
      parts << { text: message.content, thoughtSignature: text_signature }.compact
    end

    message.tool_calls.each_with_index do |tc, index|
      signature = call_signatures[tc.call_id]
      # Gemini requires a signature on the first call of a step.
      signature ||= PLACEHOLDER_SIGNATURE if index.zero?
      parts << {
        functionCall: {
          id: gemini_call_id(tc.call_id),
          name: encode_tool_name(tc.name),
          args: parse_tool_arguments(tc.arguments),
        }.compact,
        thoughtSignature: signature,
      }.compact
    end

    { role: "model", parts: parts }
  end

  # @rbs file: Riffer::Messages::User::FilePart
  # @rbs return: Hash[Symbol, untyped]
  def convert_file_part_to_gemini_format(file)
    { inlineData: { mimeType: file.media_type, data: file.data } }
  end

  # @rbs tool: singleton(Riffer::Tool)
  # @rbs return: Hash[Symbol, untyped]
  def convert_tool_to_gemini_format(tool)
    {
      name: encode_tool_name(tool.name),
      description: tool.description,
      parametersJsonSchema: tool.parameters_schema,
    }
  end

  # @rbs args: untyped
  # @rbs return: String
  def encode_tool_arguments(args)
    return "{}" unless args

    args.is_a?(String) ? args : args.to_json
  end

  # @rbs model: String
  # @rbs method: String
  # @rbs return: String
  def api_path(model, method)
    validate_model!(model)
    "v1beta/models/#{model}:#{method}"
  end

  # @rbs model: String
  # @rbs return: void
  def validate_model!(model)
    return if model.match?(VALID_MODEL_PATTERN)

    raise Riffer::ArgumentError,
          "Invalid model name: #{model.inspect}. Model must contain only alphanumeric characters, " \
          "hyphens, dots, and underscores."
  end
end
