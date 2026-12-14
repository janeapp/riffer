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

  #--
  #: () -> void
  def initialize
    super
    depends_on "openai"
  end

  private

  #--
  #: (untyped) -> Hash[Symbol, untyped]
  def reasoning_params(reasoning)
    { reasoning_effort: reasoning }
  end

  # The spec has no reasoning field, so a vendor that streams reasoning overrides this and +streamed_reasoning+. The
  # openai gem's models drop fields outside the spec, so read the vendor's own from the raw data hash, +delta.to_h+.
  # +accumulated+ starts empty for each stream; return the text fragments to emit as they arrive.
  #--
  #: (untyped, Hash[untyped, untyped]) -> Array[String]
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

  # The upstream model's own finish reason, for a vendor that reports one beside the normalized one. It is outside
  # the spec, so only +choice.to_h+ carries it.
  #--
  #: (untyped) -> untyped
  def native_finish_reason(_choice)
    nil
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

    params.merge!(reasoning_params(reasoning)) if reasoning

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
  #: (Hash[Symbol, untyped]) -> untyped
  def execute_generate(params)
    client.chat.completions.create(**params)
  end

  #--
  #: (untyped) -> Riffer::Providers::TokenUsage?
  def extract_token_usage(response)
    typed_response = response #: OpenAI::Models::Chat::ChatCompletion
    usage = typed_response.usage
    return nil unless usage

    build_token_usage(usage)
  end

  #--
  #: (untyped) -> Riffer::Providers::TokenUsage
  def build_token_usage(usage)
    apply_pricing(
      Riffer::Providers::TokenUsage.new(
        input_tokens: usage.prompt_tokens,
        output_tokens: usage.completion_tokens,
        cache_read_tokens: usage.prompt_tokens_details&.cached_tokens,
      ),
    )
  end

  #--
  #: (untyped) -> Riffer::Providers::FinishReason?
  def extract_finish_reason(response)
    typed_response = response #: OpenAI::Models::Chat::ChatCompletion
    choice = typed_response.choices.first
    build_finish_reason(choice&.finish_reason, native: choice && native_finish_reason(choice))
  end

  #--
  #: (untyped) -> String?
  def extract_model(response)
    typed_response = response #: OpenAI::Models::Chat::ChatCompletion
    typed_response.model
  end

  #--
  #: (untyped, ?native: untyped) -> Riffer::Providers::FinishReason?
  def build_finish_reason(finish_reason, native: nil)
    return nil unless finish_reason

    normalized = finish_reason.to_s
    return nil if normalized.empty?

    raw = native.to_s.empty? ? normalized : native.to_s
    Riffer::Providers::FinishReason.new(reason: FINISH_REASONS.fetch(normalized, :other), raw: raw)
  end

  #--
  #: (untyped) -> String
  def extract_content(response)
    typed_response = response #: OpenAI::Models::Chat::ChatCompletion
    typed_response.choices.first&.message&.content || ""
  end

  #--
  #: (untyped) -> Array[Riffer::Messages::Assistant::ToolCall]
  def extract_tool_calls(response)
    typed_response = response #: OpenAI::Models::Chat::ChatCompletion
    message = typed_response.choices.first&.message
    return [] unless message

    tool_calls = message.tool_calls
    return [] if tool_calls.nil? || tool_calls.empty?

    tool_calls.filter_map do |tc|
      next unless tc.is_a?(::OpenAI::Models::Chat::ChatCompletionMessageFunctionToolCall)

      Riffer::Messages::Assistant::ToolCall.new(
        call_id: tc.id,
        name: decode_tool_name(tc.function.name, tools: @current_tools),
        arguments: tc.function.arguments,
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

    # stream_raw, not stream: stream aggregates chunks into higher-level
    # events, but mapping to Riffer::StreamEvents needs the raw deltas.
    stream = client.chat.completions.stream_raw(**stream_params)
    begin
      stream.each do |chunk|
        handle_stream_chunk(chunk, state: state, yielder: yielder)
      end
    ensure
      # The OpenAI SDK does not auto-close the SSE socket on iteration
      # interrupt, so close explicitly. Idempotent and a no-op after EOF.
      stream.close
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
  #: (untyped, state: Hash[Symbol, untyped], yielder: Riffer::Providers::_EventSink) -> void
  def handle_stream_chunk(chunk, state:, yielder:)
    typed_chunk = chunk #: OpenAI::Models::Chat::ChatCompletionChunk
    choice = typed_chunk.choices&.first
    delta = choice&.delta
    state[:model] = typed_chunk.model || state[:model]

    if delta
      handle_text_delta(delta, state: state, yielder: yielder)
      handle_reasoning_delta(delta, state: state, yielder: yielder)
      handle_tool_call_deltas(delta, state: state, yielder: yielder)
    end

    state[:finish_reason] = choice.finish_reason if choice&.finish_reason
    state[:native_finish_reason] = (choice && native_finish_reason(choice)) || state[:native_finish_reason]

    emit_tool_call_done_events(state: state, yielder: yielder) if choice && finish_reason_is_tool_calls?(choice)

    return unless typed_chunk.usage

    yielder << Riffer::StreamEvents::TokenUsageDone.new(token_usage: build_token_usage(typed_chunk.usage))
  end

  #--
  #: (untyped, state: Hash[Symbol, untyped], yielder: Riffer::Providers::_EventSink) -> void
  def handle_text_delta(delta, state:, yielder:)
    typed_delta = delta #: OpenAI::Models::Chat::ChatCompletionChunk::Choice::Delta
    content = typed_delta.content
    return if content.nil? || content.empty?

    state[:text] << content
    yielder << Riffer::StreamEvents::TextDelta.new(content)
  end

  #--
  #: (untyped, state: Hash[Symbol, untyped], yielder: Riffer::Providers::_EventSink) -> void
  def handle_reasoning_delta(delta, state:, yielder:)
    accumulate_reasoning_delta(delta, state[:reasoning]).each do |text|
      yielder << Riffer::StreamEvents::ReasoningDelta.new(text)
    end
  end

  #--
  #: (untyped, state: Hash[Symbol, untyped], yielder: Riffer::Providers::_EventSink) -> void
  def handle_tool_call_deltas(delta, state:, yielder:)
    typed_delta = delta #: OpenAI::Models::Chat::ChatCompletionChunk::Choice::Delta
    tool_calls = typed_delta.tool_calls
    return if tool_calls.nil? || tool_calls.empty?

    tool_calls.each do |tc|
      entry = state[:tool_calls][tc.index] ||= { id: nil, name: nil, arguments: +"" }
      entry[:id] = tc.id if tc.id

      fn = tc.function
      next unless fn

      entry[:name] = decode_tool_name(fn.name, tools: @current_tools) if fn.name

      args_delta = fn.arguments
      next if args_delta.nil? || args_delta.empty?

      entry[:arguments] << args_delta
      yielder << Riffer::StreamEvents::ToolCallDelta.new(
        item_id: entry[:id] || "tool_#{tc.index}",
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
  #: (untyped) -> bool
  def finish_reason_is_tool_calls?(choice)
    typed_choice = choice #: OpenAI::Models::Chat::ChatCompletionChunk::Choice
    typed_choice.finish_reason.to_s == "tool_calls"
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
