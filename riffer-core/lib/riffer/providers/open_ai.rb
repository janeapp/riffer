# frozen_string_literal: true
# rbs_inline: enabled

require "json"

class Riffer::Providers::OpenAI < Riffer::Providers::Base
  WEB_SEARCH_TOOL_TYPE = "web_search_preview" #: String

  # Without this include, a web_search_call's search action carries no sources.
  WEB_SEARCH_SOURCES_INCLUDE = "web_search_call.action.sources" #: String

  # The Responses API has no finish_reason field, and an +incomplete+ status is only meaningful
  # together with <tt>incomplete_details.reason</tt>.
  FINISH_REASONS = {
    "completed" => :stop,
    "incomplete" => {
      "max_output_tokens" => :length,
      "content_filter" => :content_filter,
    },
    "failed" => :error,
    "cancelled" => :other,
    "in_progress" => :other,
    "queued" => :other,
  }.freeze #: Hash[String, Symbol | Hash[String, Symbol]]

  #--
  #: () -> String
  def self.semconv_provider_name
    "openai"
  end

  #--
  #: () -> void
  def initialize
    super
    depends_on "openai"
  end

  #--
  #: (Riffer::Messages::User::FilePart) -> Symbol
  def file_delivery(file)
    file.image? ? :url : :base64
  end

  private

  #--
  #: () -> untyped
  def global_client
    Riffer.config.openai.client
  end

  #--
  #: () -> untyped
  def build_client
    # The SDK falls back to +OPENAI_API_KEY+ / +OPENAI_BASE_URL+ only for a missing argument; an
    # explicit nil suppresses that fallback.
    ::OpenAI::Client.new(**{
      api_key: Riffer.config.openai.api_key,
      base_url: Riffer.config.openai.base_url,
    }.compact)
  end

  #--
  #: (Symbol) -> Hash[Symbol, untyped]
  def default_reasoning_options(level)
    { reasoning: level == :off ? "none" : level.to_s }
  end

  #--
  #: (Array[Riffer::Messages::Base], String?, Hash[Symbol, untyped]) -> Hash[Symbol, untyped]
  def build_request_params(messages, model, options)
    reasoning = options[:reasoning]
    tools = options[:tools]
    structured_output = options[:structured_output]
    web_search = options[:web_search]
    tags = options[:tags] || {}

    params = {
      input: convert_messages_to_openai_format(messages, deferred_tools: options[:deferred_tools] || []),
      model: model,
      reasoning: reasoning && {
        effort: reasoning,
        summary: "auto",
      },
      **options.except(:reasoning, :tools, :structured_output, :web_search, :tags, :deferred_tools),
    } #: Hash[Symbol, untyped]

    unless tags.empty?
      params[:metadata] = (params[:metadata] || {}).merge(tags)
      user_id = tags["user_id"]
      params[:safety_identifier] = user_id if user_id
    end

    openai_tools = [] #: Array[Hash[Symbol, untyped]]
    openai_tools.concat(tools.map { |t| convert_tool_to_openai_format(t) }) if tools && !tools.empty?

    if web_search
      web_search_tool = { type: WEB_SEARCH_TOOL_TYPE }
      web_search_tool.merge!(web_search) if web_search.is_a?(Hash)
      openai_tools << web_search_tool
      params[:include] = [*params[:include], WEB_SEARCH_SOURCES_INCLUDE].uniq(&:to_s)
    end

    if structured_output
      # OpenAI requires strict mode schemas.
      # https://platform.openai.com/docs/guides/structured-outputs#all-fields-must-be-required
      params[:text] = {
        format: {
          type: "json_schema",
          name: "response",
          schema: structured_output.json_schema(strict: true),
          strict: true,
        },
      }
    end

    params[:tools] = openai_tools unless openai_tools.empty?

    params.compact
  end

  #--
  #: (Hash[Symbol, untyped]) -> untyped
  def execute_generate(params)
    client.responses.create(params)
  end

  #--
  #: (untyped) -> Riffer::Providers::TokenUsage?
  def extract_token_usage(response)
    typed_response = response #: OpenAI::Models::Responses::Response
    usage = typed_response.usage
    return nil unless usage

    build_token_usage(usage)
  end

  #--
  #: (untyped) -> Riffer::Providers::TokenUsage
  def build_token_usage(usage)
    apply_pricing(
      Riffer::Providers::TokenUsage.new(
        input_tokens: usage.input_tokens,
        output_tokens: usage.output_tokens,
        cache_read_tokens: usage.input_tokens_details&.cached_tokens,
      ),
    )
  end

  #--
  #: (untyped) -> Riffer::Providers::FinishReason?
  def extract_finish_reason(response)
    build_finish_reason(response)
  end

  #--
  #: (untyped) -> String?
  def extract_response_model(response)
    typed_response = response #: OpenAI::Models::Responses::Response
    typed_response.model&.to_s
  end

  #--
  #: (untyped) -> Riffer::Providers::FinishReason?
  def build_finish_reason(response)
    typed_response = response #: OpenAI::Models::Responses::Response
    status = typed_response.status&.to_s
    return nil unless status

    detail = finish_detail(typed_response, status)
    mapping = FINISH_REASONS.fetch(status, :other)
    reason = mapping.is_a?(Hash) ? mapping.fetch(detail.to_s, :other) : mapping
    # A completed response signals tool use only through its output items.
    reason = :tool_calls if reason == :stop && !extract_tool_calls(typed_response).empty?

    Riffer::Providers::FinishReason.new(reason: reason, raw: detail || status)
  end

  #--
  #: (untyped, String) -> String?
  def finish_detail(response, status)
    typed_response = response #: OpenAI::Models::Responses::Response

    case status
    when "incomplete" then typed_response.incomplete_details&.reason&.to_s
    when "failed" then typed_response.error&.code&.to_s
    end
  end

  #--
  #: (untyped) -> String
  def extract_content(response)
    typed_response = response #: OpenAI::Models::Responses::Response

    typed_response.output.flat_map do |item|
      next [] unless item.is_a?(::OpenAI::Models::Responses::ResponseOutputMessage)

      item.content.filter_map { |c| c.text if c.is_a?(::OpenAI::Models::Responses::ResponseOutputText) }
    end.join
  end

  #--
  #: (untyped) -> Array[Riffer::Messages::Assistant::ToolCall]
  def extract_tool_calls(response)
    typed_response = response #: OpenAI::Models::Responses::Response
    tool_calls = [] #: Array[Riffer::Messages::Assistant::ToolCall]

    typed_response.output.each do |item|
      next unless item.is_a?(::OpenAI::Models::Responses::ResponseFunctionToolCall)
      # A call cut off by max_output_tokens has truncated arguments that can't be run.
      next if item.status == :incomplete

      tool_calls << Riffer::Messages::Assistant::ToolCall.new(
        call_id: item.call_id,
        name: decode_tool_name(item.name, tools: @current_tools),
        arguments: item.arguments,
      )
    end

    tool_calls
  end

  #--
  #: (untyped) -> Array[Riffer::Messages::Assistant::ReasoningPart]
  def extract_reasoning(response)
    typed_response = response #: OpenAI::Models::Responses::Response
    typed_response.output.
      grep(::OpenAI::Models::Responses::ResponseReasoningItem).
      flat_map { |item| build_reasoning_parts(item) }
  end

  # The trailing +:encrypted+ part is always present, even without a payload, so the item's id
  # survives for replay: with +store+ on, OpenAI resolves the item from the id alone.
  #--
  #: (untyped) -> Array[Riffer::Messages::Assistant::ReasoningPart]
  def build_reasoning_parts(item)
    typed_item = item #: OpenAI::Models::Responses::ResponseReasoningItem
    id = typed_item.id
    summaries = typed_item.summary.map { |summary| build_reasoning_part(type: :summary, id: id, text: summary.text) }
    texts = (typed_item.content || []).map { |content| build_reasoning_part(type: :text, id: id, text: content.text) }

    [*summaries, *texts, build_reasoning_part(type: :encrypted, id: id, data: typed_item.encrypted_content)]
  end

  #--
  #: (type: Symbol, id: String, ?text: String?, ?data: String?) -> Riffer::Messages::Assistant::ReasoningPart
  def build_reasoning_part(type:, id:, text: nil, data: nil)
    Riffer::Messages::Assistant::ReasoningPart.new(type: type, text: text, data: data, id: id, format: reasoning_format)
  end

  # Distinct from OpenRouter's +openai-responses-v1+: reasoning relayed through OpenRouter is
  # encrypted and stored under OpenRouter's organization, so neither side can replay the other's.
  #--
  #: () -> String
  def reasoning_format
    "openai-v1"
  end

  #--
  #: (Hash[Symbol, untyped], Riffer::Providers::_EventSink) -> void
  def execute_stream(params, yielder)
    current_state = {
      text: nil,
      tool_names: {},
    } #: Hash[Symbol, untyped]

    stream_completed = false

    stream = client.responses.stream(params)
    begin
      stream.each do |event|
        case event.type
        when :"response.output_item.added"
          if event.item&.type == :function_call
            handle_output_item_added_function_call(event, state: current_state, yielder: yielder)
          end
        when :"response.output_text.delta"
          handle_output_text_delta(event, state: current_state, yielder: yielder)
        when :"response.reasoning_summary_text.delta"
          handle_reasoning_summary_text_delta(event, state: current_state, yielder: yielder)
        when :"response.function_call_arguments.delta"
          handle_function_call_arguments_delta(event, state: current_state, yielder: yielder)
        when :"response.web_search_call.in_progress"
          handle_web_search_status(event, status: "in_progress", yielder: yielder)
        when :"response.web_search_call.searching"
          handle_web_search_status(event, status: "searching", yielder: yielder)
        when :"response.web_search_call.completed"
          handle_web_search_status(event, status: "completed", yielder: yielder)
        when :"response.output_item.done"
          case event.item&.type
          when :function_call then handle_output_item_done_function_call(event, yielder: yielder)
          when :web_search_call then handle_output_item_done_web_search(event, yielder: yielder)
          when :reasoning then handle_output_item_done_reasoning(event, yielder: yielder)
          end
        when :"response.completed", :"response.incomplete", :"response.failed"
          stream_completed = true
          handle_response_finished(event, state: current_state, yielder: yielder)
        end
      end
    ensure
      # The SDK doesn't close the SSE socket when iteration is interrupted (raise / fiber
      # cancellation), so it leaks until GC. close is idempotent and a no-op after EOF.
      stream.close
    end

    return if stream_completed

    raise Riffer::IncompleteStreamError,
          "OpenAI Responses stream ended without a response.completed, response.incomplete, or response.failed event"
  end

  #--
  #: (untyped, state: Hash[Symbol, untyped], yielder: Riffer::Providers::_EventSink) -> void
  def handle_output_item_added_function_call(event, state:, yielder:)
    state[:tool_names][event.item.id] = decode_tool_name(event.item.name, tools: @current_tools)
  end

  #--
  #: (untyped, state: Hash[Symbol, untyped], yielder: Riffer::Providers::_EventSink) -> void
  def handle_output_text_delta(event, state:, yielder:)
    # << avoids += copying the whole buffer per delta (O(n^2)); safe because
    # nothing reads the buffer before the response finishes and TextDone takes it.
    state[:text] ||= +""
    state[:text] << event.delta
    yielder << Riffer::StreamEvents::TextDelta.new(event.delta)
  end

  #--
  #: (untyped, state: Hash[Symbol, untyped], yielder: Riffer::Providers::_EventSink) -> void
  def handle_reasoning_summary_text_delta(event, state:, yielder:)
    yielder << Riffer::StreamEvents::ReasoningDelta.new(event.delta)
  end

  #--
  #: (untyped, state: Hash[Symbol, untyped], yielder: Riffer::Providers::_EventSink) -> void
  def handle_function_call_arguments_delta(event, state:, yielder:)
    yielder << Riffer::StreamEvents::ToolCallDelta.new(
      item_id: event.item_id,
      name: state[:tool_names][event.item_id],
      arguments_delta: event.delta,
    )
  end

  # Emitted from the finished item rather than function_call_arguments.done, because only the
  # item's status marks a call cut off by max_output_tokens, whose arguments can't be run.
  #--
  #: (untyped, yielder: Riffer::Providers::_EventSink) -> void
  def handle_output_item_done_function_call(event, yielder:)
    item = event.item
    return if item.status == :incomplete

    yielder << Riffer::StreamEvents::ToolCallDone.new(
      item_id: item.id,
      call_id: item.call_id,
      name: decode_tool_name(item.name, tools: @current_tools),
      arguments: item.arguments,
    )
  end

  #--
  #: (untyped, state: Hash[Symbol, untyped], yielder: Riffer::Providers::_EventSink) -> void
  def handle_response_finished(event, state:, yielder:)
    yielder << Riffer::StreamEvents::TextDone.new(state[:text]) if state[:text]

    response = event.response
    return unless response

    yield_finish_reason(yielder, build_finish_reason(response))
    yield_response_model(yielder, extract_response_model(response))

    usage = response.usage
    return unless usage

    yielder << Riffer::StreamEvents::TokenUsageDone.new(token_usage: build_token_usage(usage))
  end

  #--
  #: (untyped, status: String, yielder: Riffer::Providers::_EventSink) -> void
  def handle_web_search_status(_event, status:, yielder:)
    yielder << Riffer::StreamEvents::WebSearchStatus.new(status)
  end

  #--
  #: (untyped, yielder: Riffer::Providers::_EventSink) -> void
  def handle_output_item_done_web_search(event, yielder:)
    action = event.item.action
    case action
    when ::OpenAI::Models::Responses::ResponseFunctionWebSearch::Action::OpenPage
      # OpenPage carries a url but no query or sources, so it doesn't fit WebSearchDone.
      yielder << Riffer::StreamEvents::WebSearchStatus.new("open_page", url: action.url)
    when ::OpenAI::Models::Responses::ResponseFunctionWebSearch::Action::Search
      sources = (action.sources || []).map { |s| { title: nil, url: s.url } }
      yielder << Riffer::StreamEvents::WebSearchDone.new(action.query || "", sources: sources)
    end
  end

  #--
  #: (untyped, yielder: Riffer::Providers::_EventSink) -> void
  def handle_output_item_done_reasoning(event, yielder:)
    build_reasoning_parts(event.item).each { |part| yielder << Riffer::StreamEvents::ReasoningDone.new(part) }
  end

  #--
  #: (Array[Riffer::Messages::Base], deferred_tools: Array[singleton(Riffer::Tool)]) -> Array[Hash[Symbol, untyped]]
  def convert_messages_to_openai_format(messages, deferred_tools:)
    messages.flat_map do |message|
      case message
      when Riffer::Messages::System
        { role: "developer", content: message.content }
      when Riffer::Messages::User
        if message.files.empty?
          { role: "user", content: message.content }
        else
          content = [{ type: "input_text", text: message.content }]
          message.files.each { |file| content << convert_file_part_to_openai_format(file) }
          { role: "user", content: content }
        end
      when Riffer::Messages::Assistant
        convert_assistant_to_openai_format(message, deferred_tools: deferred_tools)
      when Riffer::Messages::Tool
        output = {
          type: "function_call_output",
          call_id: message.tool_call_id,
          output: message.content,
        }
        loaded = loaded_deferred_tools(message, deferred_tools)
        # A repeat load is sent again: a load that brings no definitions leaves the model unsure it worked, and
        # it keeps calling the loading tool instead of the loaded one.
        loaded.empty? ? output : [output, convert_additional_tools_to_openai_format(loaded)]
      else
        raise Riffer::ArgumentError, "unsupported message type: #{message.class}"
      end
    end
  end

  #--
  #: (Riffer::Messages::Tool, Array[singleton(Riffer::Tool)]) -> Array[singleton(Riffer::Tool)]
  def loaded_deferred_tools(message, deferred_tools)
    return [] if message.error?

    names = message.loaded_tools.map(&:name)
    deferred_tools.select { |tool| names.include?(tool.name) }
  end

  #--
  #: (Array[singleton(Riffer::Tool)]) -> Hash[Symbol, untyped]
  def convert_additional_tools_to_openai_format(tools)
    { type: "additional_tools", role: "developer", tools: tools.map { |tool| convert_tool_to_openai_format(tool) } }
  end

  #--
  #: (Riffer::Messages::Assistant, deferred_tools: Array[singleton(Riffer::Tool)]) -> Array[Hash[Symbol, untyped]]
  def convert_assistant_to_openai_format(message, deferred_tools:)
    items = convert_reasoning_to_openai_format(message.reasoning)

    if message.tool_calls.empty?
      items << { role: "assistant", content: message.content }
    else
      if message.content && !message.content.empty?
        items << { type: "message", role: "assistant",
                   content: message.content, }
      end
      message.tool_calls.each do |tc|
        name = encode_tool_name(tc.name)
        items << {
          type: "function_call",
          call_id: tc.call_id,
          name: name,
          # The API rejects a replayed call to a tool loaded through additional_tools unless it carries the
          # namespace the model returned, which is always the tool's own name; it accepts one on an unloaded call too.
          namespace: (name if deferred_tools.any? { |tool| tool.name == tc.name }),
          arguments: JSON.generate(parse_tool_arguments(tc.arguments)),
        }.compact
      end
    end

    items
  end

  #--
  #: (Array[Riffer::Messages::Assistant::ReasoningPart]) -> Array[Hash[Symbol, untyped]]
  def convert_reasoning_to_openai_format(reasoning)
    reasoning.
      select { |part| part.format == reasoning_format }.
      chunk_while { |a, b| a.id == b.id }.
      map { |parts| convert_reasoning_item_to_openai_format(parts) }
  end

  #--
  #: (Array[Riffer::Messages::Assistant::ReasoningPart]) -> Hash[Symbol, untyped]
  def convert_reasoning_item_to_openai_format(parts)
    summary = parts.filter_map { |part| { type: "summary_text", text: part.text.to_s } if part.type == :summary }
    content = parts.filter_map { |part| { type: "reasoning_text", text: part.text.to_s } if part.type == :text }

    {
      type: "reasoning",
      id: parts.first&.id,
      summary: summary,
      content: content.empty? ? nil : content,
      encrypted_content: parts.find { |part| part.type == :encrypted }&.data,
    }.compact
  end

  #--
  #: (Riffer::Messages::User::FilePart) -> Hash[Symbol, untyped]
  def convert_file_part_to_openai_format(file)
    if file.image?
      image_url = file.inline_data? ? "data:#{file.media_type};base64,#{file.data}" : file.url
      { type: "input_image", image_url: image_url }
    else
      data_uri = "data:#{file.media_type};base64,#{file.data}"
      { type: "input_file", file_data: data_uri, filename: document_filename(file) }
    end
  end

  # The API rejects file data without a filename.
  #--
  #: (Riffer::Messages::User::FilePart) -> String
  def document_filename(file)
    file.filename || "file#{file.extension}"
  end

  #--
  #: (singleton(Riffer::Tool)) -> Hash[Symbol, untyped]
  def convert_tool_to_openai_format(tool)
    {
      type: "function",
      name: encode_tool_name(tool.name),
      description: tool.description,
      parameters: tool.parameters_schema(strict: true),
      strict: true,
    }
  end
end
