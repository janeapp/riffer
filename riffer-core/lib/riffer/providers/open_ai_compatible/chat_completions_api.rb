# frozen_string_literal: true
# rbs_inline: enabled

require "json"

class Riffer::Providers::OpenAICompatible::ChatCompletionsAPI < Riffer::Providers::Base
  include Riffer::Providers::OpenAICompatible::Shared

  FINISH_REASONS = {
    "stop" => :stop,
    "length" => :length,
    "tool_calls" => :tool_calls,
    "function_call" => :tool_calls,
    "content_filter" => :content_filter,
    "error" => :error,
  }.freeze #: Hash[String, Symbol]

  # The spec has no reasoning field; vendors return the text in one of these, and some pick it per model.
  REASONING_FIELDS = %i[reasoning_content reasoning].freeze #: Array[Symbol]

  private

  # @rbs reasoning: untyped
  # @rbs return: Hash[Symbol, untyped]
  def reasoning_params(reasoning)
    { reasoning_effort: reasoning }
  end

  # Tags captured reasoning as this vendor's, so another vendor's is never replayed to it.
  #
  # @rbs return: String?
  def reasoning_format
    nil
  end

  # @rbs response: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Array[Riffer::Messages::Assistant::ReasoningPart]
  def extract_reasoning(response, request:)
    message = response.dig(:choices, 0, :message) || {} #: Hash[Symbol, untyped]
    field = present_reasoning_field(message)
    field ? [build_plain_text_reasoning_part(field, message[field])] : []
  end

  # +accumulated+ starts empty for each stream; return the text fragments to emit as they arrive.
  #
  # @rbs delta: Hash[Symbol, untyped]
  # @rbs accumulated: Hash[untyped, untyped]
  # @rbs return: Array[String]
  def accumulate_reasoning_delta(delta, accumulated)
    field = present_reasoning_field(delta)
    return [] unless field

    (accumulated[field] ||= +"") << delta[field]
    [delta[field]]
  end

  # @rbs accumulated: Hash[untyped, untyped]
  # @rbs return: Array[Riffer::Messages::Assistant::ReasoningPart]
  def streamed_reasoning(accumulated)
    accumulated.map { |field, text| build_plain_text_reasoning_part(field, text) }
  end

  # Vendors that take reasoning back expect it unchanged, under the field it came in.
  #
  # @rbs reasoning: Array[Riffer::Messages::Assistant::ReasoningPart]
  # @rbs return: Hash[Symbol, untyped]
  def reasoning_replay_params(reasoning)
    return {} unless reasoning_format

    REASONING_FIELDS.filter_map do |field|
      format = plain_text_reasoning_format(field)
      texts = reasoning.filter_map { |part| part.text if part.format == format }
      [field, texts.join("\n\n")] unless texts.empty?
    end.to_h
  end

  # @rbs message: Hash[Symbol, untyped]
  # @rbs return: Symbol?
  def present_reasoning_field(message)
    REASONING_FIELDS.find { |field| !message[field].to_s.empty? }
  end

  # @rbs field: Symbol
  # @rbs text: String
  # @rbs return: Riffer::Messages::Assistant::ReasoningPart
  def build_plain_text_reasoning_part(field, text)
    Riffer::Messages::Assistant::ReasoningPart.new(type: :text, text: text, format: plain_text_reasoning_format(field))
  end

  # @rbs field: Symbol
  # @rbs return: String?
  def plain_text_reasoning_format(field)
    reasoning_format && "#{reasoning_format}:#{field}"
  end

  # The upstream model's own finish reason, for a vendor that reports one beside the normalized one.
  #
  # @rbs (Hash[Symbol, untyped] _choice) -> String?
  def native_finish_reason(_choice)
    nil
  end

  # Relative to the client's base URL.
  #
  # @rbs (String? _model, stream: bool) -> String
  def chat_completions_path(_model, stream:)
    "chat/completions"
  end

  # @rbs request: Riffer::Providers::Request
  # @rbs return: Hash[Symbol, untyped]
  def build_request_params(request)
    options = request.options
    reject_unsupported_options!(options)
    reject_native_deferred_tools!(options)
    reasoning = options[:reasoning]
    tools = options[:tools]
    structured_output = options[:structured_output]
    tags = options[:tags] || {}

    params = {
      model: request.model,
      messages: convert_messages_to_chat_completions_format(request.messages),
      **options.except(:reasoning, :tools, :deferred_tools, :structured_output, :tags),
    } #: Hash[Symbol, untyped]

    apply_tags!(params, tags)

    params.merge!(reasoning_params(reasoning)) { |_key, explicit, _default| explicit } if reasoning

    params[:tools] = tools.map { |t| convert_tool_to_chat_completions_format(t) } if tools && !tools.empty?

    if structured_output
      params[:response_format] = {
        type: "json_schema",
        json_schema: {
          name: "response",
          schema: structured_output.json_schema(strict: true),
          strict: true,
        },
      }
    end

    params.compact
  end

  # @rbs params: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs &on_response_headers: ?(Hash[String, String]) -> void
  # @rbs return: Hash[Symbol, untyped]
  def execute_generate(params, request:, &on_response_headers)
    path = chat_completions_path(params[:model], stream: false)
    call_client(:post, path, request_body(params, stream: false), on_response_headers: on_response_headers)
  end

  # @rbs usage: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Riffer::Providers::TokenUsage
  def build_token_usage(usage, request)
    apply_pricing(
      Riffer::Providers::TokenUsage.new(
        input_tokens: usage[:prompt_tokens],
        output_tokens: usage[:completion_tokens],
        cache_read_tokens: usage.dig(:prompt_tokens_details, :cached_tokens),
      ),
      request.model,
    )
  end

  # @rbs response: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Riffer::Providers::FinishReason?
  def extract_finish_reason(response, request:)
    choice = response.dig(:choices, 0)
    build_finish_reason(choice && choice[:finish_reason], native: choice && native_finish_reason(choice))
  end

  # @rbs finish_reason: String?
  # @rbs native: String?
  # @rbs return: Riffer::Providers::FinishReason?
  def build_finish_reason(finish_reason, native: nil)
    return nil if finish_reason.nil? || finish_reason.empty?

    raw = native.nil? || native.empty? ? finish_reason : native
    Riffer::Providers::FinishReason.new(reason: FINISH_REASONS.fetch(finish_reason, :other), raw: raw)
  end

  # @rbs response: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: String
  def extract_content(response, request:)
    response.dig(:choices, 0, :message, :content) || ""
  end

  # @rbs response: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Array[Riffer::Messages::Assistant::ToolCall]
  def extract_tool_calls(response, request:)
    tool_calls = response.dig(:choices, 0, :message, :tool_calls) || [] #: Array[Hash[Symbol, untyped]]

    tool_calls.filter_map do |tc|
      next unless tc[:type] == "function"

      Riffer::Messages::Assistant::ToolCall.new(
        call_id: tc[:id],
        name: decode_tool_name(tc.dig(:function, :name), tools: decodable_tools(request)),
        arguments: tc.dig(:function, :arguments),
      )
    end
  end

  # @rbs params: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs request: Riffer::Providers::Request
  # @rbs &on_response_headers: ?(Hash[String, String]) -> void
  # @rbs return: void
  def execute_stream(params, yielder, request:, &on_response_headers)
    # Chat Completions omits usage from streams unless explicitly opted in.
    stream_options = (params[:stream_options] || {}).merge(include_usage: true)
    stream_params = supports_option?(:stream_options) ? params.merge(stream_options: stream_options) : params

    state = {
      text: +"",
      reasoning: {},
      tool_calls: {},
      finish_reason: nil,
      native_finish_reason: nil,
      model: nil,
      done: false,
    } #: Hash[Symbol, untyped]
    decoder = Riffer::Wire::SSE.new

    path = chat_completions_path(params[:model], stream: true)
    body = request_body(stream_params, stream: true)
    call_client(:post_stream, path, body, on_response_headers: on_response_headers) do |chunk, headers|
      decoder.feed(chunk) do |data, _event|
        # Chat Completions ends the stream with a non-JSON [DONE] sentinel.
        if data.start_with?("[DONE]")
          state[:done] = true
          next
        end

        handle_stream_chunk(
          JSON.parse(data, symbolize_names: true),
          state: state,
          yielder: yielder,
          request: request,
          headers: headers,
        )
      end
    end

    # Some vendors omit one of the two, so either marks a complete stream.
    unless state[:done] || state[:finish_reason]
      raise Riffer::IncompleteStreamError, "Chat Completions stream ended without a finish_reason or [DONE]"
    end

    # Chat Completions has no per-tool terminal event, so flush any leftover
    # tool calls here in case finish_reason is missing or not "tool_calls".
    emit_tool_call_done_events(state: state, yielder: yielder) unless state[:tool_calls].empty?

    yielder << Riffer::StreamEvents::TextDone.new(state[:text]) unless state[:text].empty?
    streamed_reasoning(state[:reasoning]).each { |part| yielder << Riffer::StreamEvents::ReasoningDone.new(part) }
    yield_finish_reason(yielder, build_finish_reason(state[:finish_reason], native: state[:native_finish_reason]),
                        model: state[:model],)
  end

  # @rbs chunk: Hash[Symbol, untyped]
  # @rbs state: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs request: Riffer::Providers::Request
  # @rbs headers: Hash[String, String]
  # @rbs return: void
  def handle_stream_chunk(chunk, state:, yielder:, request:, headers:)
    error = chunk[:error]
    if error
      message = "Chat Completions stream error (#{error[:code]}): #{error[:message]}"
      raise Riffer::APIError.new(message, body: chunk.to_json, headers: headers)
    end

    choice = chunk.dig(:choices, 0)
    delta = choice && choice[:delta]
    state[:model] = chunk[:model] || state[:model]

    if delta
      handle_text_delta(delta, state: state, yielder: yielder)
      handle_reasoning_delta(delta, state: state, yielder: yielder)
      handle_tool_call_deltas(delta, state: state, yielder: yielder, request: request)
    end

    finish_reason = choice && choice[:finish_reason]
    state[:finish_reason] = finish_reason unless finish_reason.nil? || finish_reason.empty?
    state[:native_finish_reason] = (choice && native_finish_reason(choice)) || state[:native_finish_reason]

    emit_tool_call_done_events(state: state, yielder: yielder) if finish_reason == "tool_calls"

    usage = chunk[:usage]
    return unless usage

    yielder << Riffer::StreamEvents::TokenUsageDone.new(token_usage: build_token_usage(usage, request))
  end

  # @rbs delta: Hash[Symbol, untyped]
  # @rbs state: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs return: void
  def handle_text_delta(delta, state:, yielder:)
    content = delta[:content]
    return if content.nil? || content.empty?

    state[:text] << content
    yielder << Riffer::StreamEvents::TextDelta.new(content)
  end

  # @rbs delta: Hash[Symbol, untyped]
  # @rbs state: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs return: void
  def handle_reasoning_delta(delta, state:, yielder:)
    accumulate_reasoning_delta(delta, state[:reasoning]).each do |text|
      yielder << Riffer::StreamEvents::ReasoningDelta.new(text)
    end
  end

  # @rbs delta: Hash[Symbol, untyped]
  # @rbs state: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs request: Riffer::Providers::Request
  # @rbs return: void
  def handle_tool_call_deltas(delta, state:, yielder:, request:)
    tool_calls = delta[:tool_calls] #: Array[Hash[Symbol, untyped]]?
    return if tool_calls.nil? || tool_calls.empty?

    tool_calls.each do |tc|
      entry = state[:tool_calls][tc[:index]] ||= { id: nil, name: nil, arguments: +"" }
      entry[:id] = tc[:id] if tc[:id]

      fn = tc[:function]
      next unless fn

      entry[:name] = decode_tool_name(fn[:name], tools: decodable_tools(request)) if fn[:name]

      args_delta = fn[:arguments]
      next if args_delta.nil? || args_delta.empty?

      entry[:arguments] << args_delta
      yielder << Riffer::StreamEvents::ToolCallDelta.new(
        item_id: entry[:id] || "tool_#{tc[:index]}",
        name: entry[:name],
        arguments_delta: args_delta,
      )
    end
  end

  # @rbs state: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs return: void
  def emit_tool_call_done_events(state:, yielder:)
    state[:tool_calls].each do |index, entry|
      fallback = "tool_#{index}"
      yielder << Riffer::StreamEvents::ToolCallDone.new(
        item_id: entry[:id] || fallback,
        call_id: entry[:id] || fallback,
        name: entry[:name],
        arguments: entry[:arguments],
      )
    end
    state[:tool_calls] = {}
  end

  # @rbs messages: Array[Riffer::Messages::Base]
  # @rbs return: Array[Hash[Symbol, untyped]]
  def convert_messages_to_chat_completions_format(messages)
    messages.flat_map do |message|
      case message
      when Riffer::Messages::System
        { role: "system", content: message.content }
      when Riffer::Messages::User
        if message.files.empty?
          { role: "user", content: message.content }
        else
          content = [{ type: "text", text: message.content }]
          message.files.each { |file| content << convert_file_part_to_chat_completions_format(file) }
          { role: "user", content: content }
        end
      when Riffer::Messages::Assistant
        convert_assistant_to_chat_completions_format(message)
      when Riffer::Messages::Tool
        { role: "tool", tool_call_id: message.tool_call_id, content: message.content }
      else
        raise Riffer::ArgumentError, "unsupported message type: #{message.class}"
      end
    end
  end

  # @rbs message: Riffer::Messages::Assistant
  # @rbs return: Hash[Symbol, untyped]
  def convert_assistant_to_chat_completions_format(message)
    msg = { role: "assistant" } #: Hash[Symbol, untyped]
    msg[:content] = message.content if message.content && !message.content.empty?

    unless message.tool_calls.empty?
      msg[:tool_calls] = message.tool_calls.map do |tc|
        {
          id: tc.call_id,
          type: "function",
          function: {
            name: encode_tool_name(tc.name),
            arguments: JSON.generate(parse_tool_arguments(tc.arguments)),
          },
        }
      end
    end

    msg.merge(reasoning_replay_params(message.reasoning))
  end

  # @rbs file: Riffer::Messages::User::FilePart
  # @rbs return: Hash[Symbol, untyped]
  def convert_file_part_to_chat_completions_format(file)
    if file.image?
      image_url = file.inline_data? ? data_uri(file) : file.url
      { type: "image_url", image_url: { url: image_url } }
    else
      { type: "file", file: { file_data: data_uri(file), filename: document_filename(file) } }
    end
  end

  # @rbs tool: singleton(Riffer::Tool)
  # @rbs return: Hash[Symbol, untyped]
  def convert_tool_to_chat_completions_format(tool)
    {
      type: "function",
      function: {
        name: encode_tool_name(tool.name),
        description: tool.description,
        parameters: tool.parameters_schema(strict: true),
        strict: tool.strict_schema?,
      },
    }
  end
end
