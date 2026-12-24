# frozen_string_literal: true
# rbs_inline: enabled

require "json"

class Riffer::Providers::OpenAICompatible::ResponsesAPI < Riffer::Providers::Base
  include Riffer::Providers::OpenAICompatible::Shared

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

  private

  # Each vendor resolves and decrypts only the reasoning items it produced, so its parts carry its own format and
  # another vendor's are never replayed to it.
  #
  # @rbs return: String
  def reasoning_format
    return "#{config_key}-v1" if config_key

    raise NotImplementedError, "Subclasses must implement #reasoning_format"
  end

  # @rbs return: bool
  def native_deferred_tools?
    false
  end

  # @rbs effort: String
  # @rbs return: Hash[Symbol, untyped]
  def reasoning_params(effort)
    { reasoning: { effort: effort, summary: "auto" } }
  end

  # @rbs (untyped _web_search) -> Hash[Symbol, untyped]
  def web_search_tool(_web_search)
    raise Riffer::ArgumentError, "#{self.class} does not support web search"
  end

  # Relative to the client's base URL.
  #
  # @rbs (String? _model, stream: bool) -> String
  def responses_path(_model, stream:)
    "responses"
  end

  # @rbs request: Riffer::Providers::Request
  # @rbs return: Hash[Symbol, untyped]
  def build_request_params(request)
    options = request.options
    reject_unsupported_options!(options)
    reject_native_deferred_tools!(options) unless native_deferred_tools?
    reasoning = options[:reasoning]
    tools = options[:tools]
    structured_output = options[:structured_output]
    web_search = options[:web_search]
    tags = options[:tags] || {}

    params = {
      input: convert_messages_to_openai_format(request.messages, deferred_tools: options[:deferred_tools] || []),
      model: request.model,
      **(reasoning ? reasoning_params(reasoning) : {}),
      **options.except(:reasoning, :tools, :structured_output, :web_search, :tags, :deferred_tools),
    } #: Hash[Symbol, untyped]

    apply_tags!(params, tags)

    openai_tools = [] #: Array[Hash[Symbol, untyped]]
    openai_tools.concat(tools.map { |t| convert_tool_to_openai_format(t) }) if tools && !tools.empty?

    if web_search
      openai_tools << web_search_tool(web_search)
      params[:include] = [*params[:include], WEB_SEARCH_SOURCES_INCLUDE].uniq(&:to_s) if supports_option?(:include)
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

  # @rbs params: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs &on_response_headers: ?(Hash[String, String]) -> void
  # @rbs return: Hash[Symbol, untyped]
  def execute_generate(params, request:, &on_response_headers)
    path = responses_path(params[:model], stream: false)
    call_client(:post, path, request_body(params, stream: false), on_response_headers: on_response_headers)
  end

  # @rbs usage: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Riffer::Providers::TokenUsage
  def build_token_usage(usage, request)
    apply_pricing(
      Riffer::Providers::TokenUsage.new(
        input_tokens: usage[:input_tokens],
        output_tokens: usage[:output_tokens],
        cache_read_tokens: usage.dig(:input_tokens_details, :cached_tokens),
      ),
      request.model,
    )
  end

  # @rbs response: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Riffer::Providers::FinishReason?
  def extract_finish_reason(response, request:)
    build_finish_reason(response, request)
  end

  # @rbs response: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Riffer::Providers::FinishReason?
  def build_finish_reason(response, request)
    status = response[:status]
    return nil unless status

    detail = finish_detail(response, status)
    mapping = FINISH_REASONS.fetch(status, :other)
    reason = mapping.is_a?(Hash) ? mapping.fetch(detail.to_s, :other) : mapping
    # A completed response signals tool use only through its output items.
    reason = :tool_calls if reason == :stop && !extract_tool_calls(response, request: request).empty?

    Riffer::Providers::FinishReason.new(reason: reason, raw: detail || status)
  end

  # @rbs response: Hash[Symbol, untyped]
  # @rbs status: String
  # @rbs return: String?
  def finish_detail(response, status)
    case status
    when "incomplete" then response.dig(:incomplete_details, :reason)
    when "failed" then response.dig(:error, :code)
    end
  end

  # @rbs response: Hash[Symbol, untyped]
  # @rbs return: Array[Hash[Symbol, untyped]]
  def output_items(response)
    response[:output] || []
  end

  # @rbs response: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: String
  def extract_content(response, request:)
    output_items(response).flat_map do |item|
      next [] unless item[:type] == "message"

      (item[:content] || []).filter_map { |content| content[:text] if content[:type] == "output_text" }
    end.join
  end

  # @rbs response: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Array[Riffer::Messages::Assistant::ToolCall]
  def extract_tool_calls(response, request:)
    output_items(response).filter_map do |item|
      next unless item[:type] == "function_call"
      # A call cut off by max_output_tokens has truncated arguments that can't be run.
      next if item[:status] == "incomplete"

      Riffer::Messages::Assistant::ToolCall.new(
        call_id: item[:call_id],
        name: decode_tool_name(item[:name], tools: decodable_tools(request)),
        arguments: item[:arguments],
      )
    end
  end

  # @rbs response: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Array[Riffer::Messages::Assistant::ReasoningPart]
  def extract_reasoning(response, request:)
    output_items(response).
      select { |item| item[:type] == "reasoning" }.
      flat_map { |item| build_reasoning_parts(item) }
  end

  # The trailing +:encrypted+ part is always present, even without a payload, so the item's id
  # survives for replay: with +store+ on, OpenAI resolves the item from the id alone.
  #
  # @rbs item: Hash[Symbol, untyped]
  # @rbs return: Array[Riffer::Messages::Assistant::ReasoningPart]
  def build_reasoning_parts(item)
    id = item[:id]
    summaries = (item[:summary] || []).map do |summary|
      build_reasoning_part(type: :summary, id: id, text: summary[:text])
    end
    texts = (item[:content] || []).map { |content| build_reasoning_part(type: :text, id: id, text: content[:text]) }

    [*summaries, *texts, build_reasoning_part(type: :encrypted, id: id, data: item[:encrypted_content])]
  end

  # @rbs type: Symbol
  # @rbs id: String
  # @rbs text: String?
  # @rbs data: String?
  # @rbs return: Riffer::Messages::Assistant::ReasoningPart
  def build_reasoning_part(type:, id:, text: nil, data: nil)
    Riffer::Messages::Assistant::ReasoningPart.new(type: type, text: text, data: data, id: id, format: reasoning_format)
  end

  # @rbs params: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs request: Riffer::Providers::Request
  # @rbs &on_response_headers: ?(Hash[String, String]) -> void
  # @rbs return: void
  def execute_stream(params, yielder, request:, &on_response_headers)
    state = { text: nil, tool_names: {}, finished: false } #: Hash[Symbol, untyped]
    decoder = Riffer::Wire::SSE.new

    path = responses_path(params[:model], stream: true)
    body = request_body(params, stream: true)
    call_client(:post_stream, path, body, on_response_headers: on_response_headers) do |chunk, headers|
      decoder.feed(chunk) do |data, _event|
        # Some Responses-compatible gateways end the stream with a non-JSON [DONE] sentinel.
        next if data.start_with?("[DONE]")

        handle_stream_event(
          JSON.parse(data, symbolize_names: true),
          state: state,
          yielder: yielder,
          request: request,
          headers: headers,
        )
      end
    end

    return if state[:finished]

    raise Riffer::IncompleteStreamError,
          "Responses stream ended without a response.completed, response.incomplete, or response.failed event"
  end

  # @rbs event: Hash[Symbol, untyped]
  # @rbs state: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs request: Riffer::Providers::Request
  # @rbs headers: Hash[String, String]
  # @rbs return: void
  def handle_stream_event(event, state:, yielder:, request:, headers:)
    case event[:type]
    when "response.output_item.added"
      if event.dig(:item, :type) == "function_call"
        handle_output_item_added_function_call(event, state: state, request: request)
      end
    when "response.output_text.delta"
      handle_output_text_delta(event, state: state, yielder: yielder)
    when "response.reasoning_summary_text.delta", "response.reasoning_text.delta"
      yielder << Riffer::StreamEvents::ReasoningDelta.new(event[:delta])
    when "response.function_call_arguments.delta"
      handle_function_call_arguments_delta(event, state: state, yielder: yielder)
    when "response.web_search_call.in_progress"
      yielder << Riffer::StreamEvents::WebSearchStatus.new("in_progress")
    when "response.web_search_call.searching"
      yielder << Riffer::StreamEvents::WebSearchStatus.new("searching")
    when "response.web_search_call.completed"
      yielder << Riffer::StreamEvents::WebSearchStatus.new("completed")
    when "response.output_item.done"
      handle_output_item_done(event[:item], yielder: yielder, request: request)
    when "response.completed", "response.incomplete", "response.failed"
      state[:finished] = true
      handle_response_finished(event, state: state, yielder: yielder, request: request)
    when "error"
      message = "Responses stream error (#{event[:code]}): #{event[:message]}"
      raise Riffer::APIError.new(message, body: event.to_json, headers: headers)
    end
  end

  # @rbs event: Hash[Symbol, untyped]
  # @rbs state: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: void
  def handle_output_item_added_function_call(event, state:, request:)
    item = event[:item]
    state[:tool_names][item[:id]] = decode_tool_name(item[:name], tools: decodable_tools(request))
  end

  # @rbs event: Hash[Symbol, untyped]
  # @rbs state: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs return: void
  def handle_output_text_delta(event, state:, yielder:)
    # << avoids += copying the whole buffer per delta (O(n^2)); safe because
    # nothing reads the buffer before the response finishes and TextDone takes it.
    state[:text] ||= +""
    state[:text] << event[:delta]
    yielder << Riffer::StreamEvents::TextDelta.new(event[:delta])
  end

  # @rbs event: Hash[Symbol, untyped]
  # @rbs state: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs return: void
  def handle_function_call_arguments_delta(event, state:, yielder:)
    yielder << Riffer::StreamEvents::ToolCallDelta.new(
      item_id: event[:item_id],
      name: state[:tool_names][event[:item_id]],
      arguments_delta: event[:delta],
    )
  end

  # @rbs item: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs request: Riffer::Providers::Request
  # @rbs return: void
  def handle_output_item_done(item, yielder:, request:)
    case item[:type]
    when "function_call" then handle_output_item_done_function_call(item, yielder: yielder, request: request)
    when "web_search_call" then handle_output_item_done_web_search(item, yielder: yielder)
    when "reasoning"
      build_reasoning_parts(item).each { |part| yielder << Riffer::StreamEvents::ReasoningDone.new(part) }
    end
  end

  # Emitted from the finished item rather than function_call_arguments.done, because only the
  # item's status marks a call cut off by max_output_tokens, whose arguments can't be run.
  #
  # @rbs item: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs request: Riffer::Providers::Request
  # @rbs return: void
  def handle_output_item_done_function_call(item, yielder:, request:)
    return if item[:status] == "incomplete"

    yielder << Riffer::StreamEvents::ToolCallDone.new(
      item_id: item[:id],
      call_id: item[:call_id],
      name: decode_tool_name(item[:name], tools: decodable_tools(request)),
      arguments: item[:arguments],
    )
  end

  # @rbs event: Hash[Symbol, untyped]
  # @rbs state: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs request: Riffer::Providers::Request
  # @rbs return: void
  def handle_response_finished(event, state:, yielder:, request:)
    yielder << Riffer::StreamEvents::TextDone.new(state[:text]) if state[:text]

    response = event[:response]
    return unless response

    finish_reason = build_finish_reason(response, request)
    yield_finish_reason(yielder, finish_reason, model: extract_model(response, request: request))

    usage = response[:usage]
    return unless usage

    yielder << Riffer::StreamEvents::TokenUsageDone.new(token_usage: build_token_usage(usage, request))
  end

  # @rbs item: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs return: void
  def handle_output_item_done_web_search(item, yielder:)
    action = item[:action] || {}
    case action[:type]
    when "open_page"
      # An open_page action carries a url but no query or sources, so it doesn't fit WebSearchDone.
      yielder << Riffer::StreamEvents::WebSearchStatus.new("open_page", url: action[:url])
    when "search"
      sources = (action[:sources] || []).map { |source| { title: nil, url: source[:url] } }
      yielder << Riffer::StreamEvents::WebSearchDone.new(action[:query] || "", sources: sources)
    end
  end

  # @rbs messages: Array[Riffer::Messages::Base]
  # @rbs deferred_tools: Array[singleton(Riffer::Tool)]
  # @rbs return: Array[Hash[Symbol, untyped]]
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

  # @rbs message: Riffer::Messages::Tool
  # @rbs deferred_tools: Array[singleton(Riffer::Tool)]
  # @rbs return: Array[singleton(Riffer::Tool)]
  def loaded_deferred_tools(message, deferred_tools)
    return [] if message.error?

    names = message.loaded_tools.map(&:name)
    deferred_tools.select { |tool| names.include?(tool.name) }
  end

  # @rbs tools: Array[singleton(Riffer::Tool)]
  # @rbs return: Hash[Symbol, untyped]
  def convert_additional_tools_to_openai_format(tools)
    { type: "additional_tools", role: "developer", tools: tools.map { |tool| convert_tool_to_openai_format(tool) } }
  end

  # @rbs message: Riffer::Messages::Assistant
  # @rbs deferred_tools: Array[singleton(Riffer::Tool)]
  # @rbs return: Array[Hash[Symbol, untyped]]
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

  # @rbs reasoning: Array[Riffer::Messages::Assistant::ReasoningPart]
  # @rbs return: Array[Hash[Symbol, untyped]]
  def convert_reasoning_to_openai_format(reasoning)
    reasoning.
      select { |part| part.format == reasoning_format }.
      chunk_while { |a, b| a.id == b.id }.
      map { |parts| convert_reasoning_item_to_openai_format(parts) }
  end

  # @rbs parts: Array[Riffer::Messages::Assistant::ReasoningPart]
  # @rbs return: Hash[Symbol, untyped]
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

  # @rbs file: Riffer::Messages::User::FilePart
  # @rbs return: Hash[Symbol, untyped]
  def convert_file_part_to_openai_format(file)
    if file.image?
      image_url = file.inline_data? ? data_uri(file) : file.url
      { type: "input_image", image_url: image_url }
    else
      { type: "input_file", file_data: data_uri(file), filename: document_filename(file) }
    end
  end

  # @rbs tool: singleton(Riffer::Tool)
  # @rbs return: Hash[Symbol, untyped]
  def convert_tool_to_openai_format(tool)
    {
      type: "function",
      name: encode_tool_name(tool.name),
      description: tool.description,
      parameters: tool.parameters_schema(strict: true),
      strict: tool.strict_schema?,
    }
  end
end
