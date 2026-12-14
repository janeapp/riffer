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

  private

  #--
  #: (untyped) -> Hash[Symbol, untyped]
  def reasoning_params(reasoning)
    { reasoning_effort: reasoning }
  end

  # The spec has no reasoning field, so a vendor that streams reasoning overrides this and +streamed_reasoning+.
  # +accumulated+ starts empty for each stream; return the text fragments to emit as they arrive.
  #--
  #: (Hash[Symbol, untyped], Hash[untyped, untyped]) -> Array[String]
  def accumulate_reasoning_delta(_delta, _accumulated)
    []
  end

  #--
  #: (Hash[untyped, untyped]) -> Array[Riffer::Messages::Assistant::ReasoningPart]
  def streamed_reasoning(_accumulated)
    []
  end

  #--
  #: (Array[Riffer::Messages::Assistant::ReasoningPart]) -> Hash[Symbol, untyped]
  def reasoning_replay_params(_reasoning)
    {}
  end

  # The upstream model's own finish reason, for a vendor that reports one beside the normalized one.
  #--
  #: (Hash[Symbol, untyped]) -> String?
  def native_finish_reason(_choice)
    nil
  end

  # Relative to the client's base URL.
  #--
  #: (String?, stream: bool) -> String
  def chat_completions_path(_model, stream:)
    "chat/completions"
  end

  #--
  #: (Array[Riffer::Messages::Base], String?, Hash[Symbol, untyped]) -> Hash[Symbol, untyped]
  def build_request_params(messages, model, options)
    reject_native_deferred_tools!(options)
    reasoning = options[:reasoning]
    tools = options[:tools]
    structured_output = options[:structured_output]
    tags = options[:tags] || {}

    params = {
      model: model,
      messages: convert_messages_to_chat_completions_format(messages),
      **options.except(:reasoning, :tools, :deferred_tools, :structured_output, :tags),
    } #: Hash[Symbol, untyped]

    unless tags.empty?
      params[:metadata] = (params[:metadata] || {}).merge(tags)
      user_id = tags["user_id"]
      params.merge!(user_id_params(user_id)) if user_id
    end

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

  #--
  #: (Hash[Symbol, untyped]) -> Hash[Symbol, untyped]
  def execute_generate(params)
    client.post(chat_completions_path(params[:model], stream: false), request_body(params, stream: false))
  end

  #--
  #: (Hash[Symbol, untyped]) -> Riffer::Providers::TokenUsage?
  def extract_token_usage(response)
    usage = response[:usage]
    return nil unless usage

    build_token_usage(usage)
  end

  #--
  #: (Hash[Symbol, untyped]) -> Riffer::Providers::TokenUsage
  def build_token_usage(usage)
    apply_pricing(
      Riffer::Providers::TokenUsage.new(
        input_tokens: usage[:prompt_tokens],
        output_tokens: usage[:completion_tokens],
        cache_read_tokens: usage.dig(:prompt_tokens_details, :cached_tokens),
      ),
    )
  end

  #--
  #: (Hash[Symbol, untyped]) -> Riffer::Providers::FinishReason?
  def extract_finish_reason(response)
    choice = response.dig(:choices, 0)
    build_finish_reason(choice && choice[:finish_reason], native: choice && native_finish_reason(choice))
  end

  #--
  #: (Hash[Symbol, untyped]) -> String?
  def extract_model(response)
    response[:model]
  end

  #--
  #: (String?, ?native: String?) -> Riffer::Providers::FinishReason?
  def build_finish_reason(finish_reason, native: nil)
    return nil if finish_reason.nil? || finish_reason.empty?

    raw = native.nil? || native.empty? ? finish_reason : native
    Riffer::Providers::FinishReason.new(reason: FINISH_REASONS.fetch(finish_reason, :other), raw: raw)
  end

  #--
  #: (Hash[Symbol, untyped]) -> String
  def extract_content(response)
    response.dig(:choices, 0, :message, :content) || ""
  end

  #--
  #: (Hash[Symbol, untyped]) -> Array[Riffer::Messages::Assistant::ToolCall]
  def extract_tool_calls(response)
    tool_calls = response.dig(:choices, 0, :message, :tool_calls) || [] #: Array[Hash[Symbol, untyped]]

    tool_calls.filter_map do |tc|
      next unless tc[:type] == "function"

      Riffer::Messages::Assistant::ToolCall.new(
        call_id: tc[:id],
        name: decode_tool_name(tc.dig(:function, :name), tools: @current_tools),
        arguments: tc.dig(:function, :arguments),
      )
    end
  end

  #--
  #: (Hash[Symbol, untyped], Riffer::Providers::_EventSink) -> void
  def execute_stream(params, yielder)
    # Chat Completions omits usage from streams unless explicitly opted in.
    stream_options = (params[:stream_options] || {}).merge(include_usage: true)
    stream_params = params.merge(stream_options: stream_options)

    state = {
      text: +"",
      reasoning: {},
      tool_calls: {},
      finish_reason: nil,
      native_finish_reason: nil,
      model: nil,
    } #: Hash[Symbol, untyped]
    decoder = Riffer::Wire::SSE.new

    path = chat_completions_path(params[:model], stream: true)
    client.post_stream(path, request_body(stream_params, stream: true)) do |chunk|
      decoder.feed(chunk) do |data, _event|
        # Chat Completions ends the stream with a non-JSON [DONE] sentinel.
        next if data.start_with?("[DONE]")

        handle_stream_chunk(JSON.parse(data, symbolize_names: true), state: state, yielder: yielder)
      end
    end

    # Chat Completions has no per-tool terminal event, so flush any leftover
    # tool calls here in case finish_reason is missing or not "tool_calls".
    emit_tool_call_done_events(state: state, yielder: yielder) unless state[:tool_calls].empty?

    yielder << Riffer::StreamEvents::TextDone.new(state[:text]) unless state[:text].empty?
    streamed_reasoning(state[:reasoning]).each { |part| yielder << Riffer::StreamEvents::ReasoningDone.new(part) }
    yield_finish_reason(yielder, build_finish_reason(state[:finish_reason], native: state[:native_finish_reason]),
                        model: state[:model],)
  end

  #--
  #: (Hash[Symbol, untyped], state: Hash[Symbol, untyped], yielder: Riffer::Providers::_EventSink) -> void
  def handle_stream_chunk(chunk, state:, yielder:)
    error = chunk[:error]
    if error
      raise Riffer::APIError.new("Chat Completions stream error (#{error[:code]}): #{error[:message]}",
                                 body: chunk.to_json,)
    end

    choice = chunk.dig(:choices, 0)
    delta = choice && choice[:delta]
    state[:model] = chunk[:model] || state[:model]

    if delta
      handle_text_delta(delta, state: state, yielder: yielder)
      handle_reasoning_delta(delta, state: state, yielder: yielder)
      handle_tool_call_deltas(delta, state: state, yielder: yielder)
    end

    finish_reason = choice && choice[:finish_reason]
    state[:finish_reason] = finish_reason if finish_reason
    state[:native_finish_reason] = (choice && native_finish_reason(choice)) || state[:native_finish_reason]

    emit_tool_call_done_events(state: state, yielder: yielder) if finish_reason == "tool_calls"

    usage = chunk[:usage]
    return unless usage

    yielder << Riffer::StreamEvents::TokenUsageDone.new(token_usage: build_token_usage(usage))
  end

  #--
  #: (Hash[Symbol, untyped], state: Hash[Symbol, untyped], yielder: Riffer::Providers::_EventSink) -> void
  def handle_text_delta(delta, state:, yielder:)
    content = delta[:content]
    return if content.nil? || content.empty?

    state[:text] << content
    yielder << Riffer::StreamEvents::TextDelta.new(content)
  end

  #--
  #: (Hash[Symbol, untyped], state: Hash[Symbol, untyped], yielder: Riffer::Providers::_EventSink) -> void
  def handle_reasoning_delta(delta, state:, yielder:)
    accumulate_reasoning_delta(delta, state[:reasoning]).each do |text|
      yielder << Riffer::StreamEvents::ReasoningDelta.new(text)
    end
  end

  #--
  #: (Hash[Symbol, untyped], state: Hash[Symbol, untyped], yielder: Riffer::Providers::_EventSink) -> void
  def handle_tool_call_deltas(delta, state:, yielder:)
    tool_calls = delta[:tool_calls] #: Array[Hash[Symbol, untyped]]?
    return if tool_calls.nil? || tool_calls.empty?

    tool_calls.each do |tc|
      entry = state[:tool_calls][tc[:index]] ||= { id: nil, name: nil, arguments: +"" }
      entry[:id] = tc[:id] if tc[:id]

      fn = tc[:function]
      next unless fn

      entry[:name] = decode_tool_name(fn[:name], tools: @current_tools) if fn[:name]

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

  #--
  #: (state: Hash[Symbol, untyped], yielder: Riffer::Providers::_EventSink) -> void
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

  #--
  #: (Array[Riffer::Messages::Base]) -> Array[Hash[Symbol, untyped]]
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

  #--
  #: (Riffer::Messages::Assistant) -> Hash[Symbol, untyped]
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

  #--
  #: (Riffer::Messages::User::FilePart) -> Hash[Symbol, untyped]
  def convert_file_part_to_chat_completions_format(file)
    if file.image?
      image_url = file.inline_data? ? "data:#{file.media_type};base64,#{file.data}" : file.url
      { type: "image_url", image_url: { url: image_url } }
    else
      data_uri = "data:#{file.media_type};base64,#{file.data}"
      { type: "file", file: { file_data: data_uri, filename: document_filename(file) } }
    end
  end

  #--
  #: (singleton(Riffer::Tool)) -> Hash[Symbol, untyped]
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
