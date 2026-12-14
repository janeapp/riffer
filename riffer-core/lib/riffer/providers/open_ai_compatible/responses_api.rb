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
  #--
  #: () -> String
  def reasoning_format
    raise NotImplementedError, "Subclasses must implement #reasoning_format"
  end

  #--
  #: () -> bool
  def native_deferred_tools?
    false
  end

  #--
  #: (String) -> Hash[Symbol, untyped]
  def reasoning_params(effort)
    { reasoning: { effort: effort, summary: "auto" } }
  end

  # The reserved user_id tag always goes in metadata; this adds the vendor's own field for it.
  #--
  #: (String) -> Hash[Symbol, untyped]
  def user_id_params(_user_id)
    {}
  end

  #--
  #: (untyped) -> Hash[Symbol, untyped]
  def web_search_tool(_web_search)
    raise Riffer::ArgumentError, "#{self.class} does not support web search"
  end

  # Relative to the client's base URL.
  #--
  #: (String?, stream: bool) -> String
  def responses_path(_model, stream:)
    "responses"
  end

  #--
  #: (Hash[Symbol, untyped], stream: bool) -> Hash[Symbol, untyped]
  def request_body(params, stream:)
    stream ? params.merge(stream: true) : params
  end

  #--
  #: (Array[Riffer::Messages::Base], String?, Hash[Symbol, untyped]) -> Hash[Symbol, untyped]
  def build_request_params(messages, model, options)
    reject_native_deferred_tools!(options) unless native_deferred_tools?
    reasoning = options[:reasoning]
    tools = options[:tools]
    structured_output = options[:structured_output]
    web_search = options[:web_search]
    tags = options[:tags] || {}

    params = {
      input: convert_messages_to_openai_format(messages, deferred_tools: options[:deferred_tools] || []),
      model: model,
      **(reasoning ? reasoning_params(reasoning) : {}),
      **options.except(:reasoning, :tools, :structured_output, :web_search, :tags, :deferred_tools),
    } #: Hash[Symbol, untyped]

    unless tags.empty?
      params[:metadata] = (params[:metadata] || {}).merge(tags)
      user_id = tags["user_id"]
      params.merge!(user_id_params(user_id)) if user_id
    end

    openai_tools = [] #: Array[Hash[Symbol, untyped]]
    openai_tools.concat(tools.map { |t| convert_tool_to_openai_format(t) }) if tools && !tools.empty?

    if web_search
      openai_tools << web_search_tool(web_search)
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
  #: (Hash[Symbol, untyped]) -> Hash[Symbol, untyped]
  def execute_generate(params)
    client.post(responses_path(params[:model], stream: false), request_body(params, stream: false))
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
        input_tokens: usage[:input_tokens],
        output_tokens: usage[:output_tokens],
        cache_read_tokens: usage.dig(:input_tokens_details, :cached_tokens),
      ),
    )
  end

  #--
  #: (Hash[Symbol, untyped]) -> Riffer::Providers::FinishReason?
  def extract_finish_reason(response)
    build_finish_reason(response)
  end

  #--
  #: (Hash[Symbol, untyped]) -> String?
  def extract_model(response)
    response[:model]
  end

  #--
  #: (Hash[Symbol, untyped]) -> Riffer::Providers::FinishReason?
  def build_finish_reason(response)
    status = response[:status]
    return nil unless status

    detail = finish_detail(response, status)
    mapping = FINISH_REASONS.fetch(status, :other)
    reason = mapping.is_a?(Hash) ? mapping.fetch(detail.to_s, :other) : mapping
    # A completed response signals tool use only through its output items.
    reason = :tool_calls if reason == :stop && !extract_tool_calls(response).empty?

    Riffer::Providers::FinishReason.new(reason: reason, raw: detail || status)
  end

  #--
  #: (Hash[Symbol, untyped], String) -> String?
  def finish_detail(response, status)
    case status
    when "incomplete" then response.dig(:incomplete_details, :reason)
    when "failed" then response.dig(:error, :code)
    end
  end

  #--
  #: (Hash[Symbol, untyped]) -> Array[Hash[Symbol, untyped]]
  def output_items(response)
    response[:output] || []
  end

  #--
  #: (Hash[Symbol, untyped]) -> String
  def extract_content(response)
    output_items(response).flat_map do |item|
      next [] unless item[:type] == "message"

      (item[:content] || []).filter_map { |content| content[:text] if content[:type] == "output_text" }
    end.join
  end

  #--
  #: (Hash[Symbol, untyped]) -> Array[Riffer::Messages::Assistant::ToolCall]
  def extract_tool_calls(response)
    output_items(response).filter_map do |item|
      next unless item[:type] == "function_call"
      # A call cut off by max_output_tokens has truncated arguments that can't be run.
      next if item[:status] == "incomplete"

      Riffer::Messages::Assistant::ToolCall.new(
        call_id: item[:call_id],
        name: decode_tool_name(item[:name], tools: @current_tools),
        arguments: item[:arguments],
      )
    end
  end

  #--
  #: (Hash[Symbol, untyped]) -> Array[Riffer::Messages::Assistant::ReasoningPart]
  def extract_reasoning(response)
    output_items(response).
      select { |item| item[:type] == "reasoning" }.
      flat_map { |item| build_reasoning_parts(item) }
  end

  # The trailing +:encrypted+ part is always present, even without a payload, so the item's id
  # survives for replay: with +store+ on, OpenAI resolves the item from the id alone.
  #--
  #: (Hash[Symbol, untyped]) -> Array[Riffer::Messages::Assistant::ReasoningPart]
  def build_reasoning_parts(item)
    id = item[:id]
    summaries = (item[:summary] || []).map do |summary|
      build_reasoning_part(type: :summary, id: id, text: summary[:text])
    end
    texts = (item[:content] || []).map { |content| build_reasoning_part(type: :text, id: id, text: content[:text]) }

    [*summaries, *texts, build_reasoning_part(type: :encrypted, id: id, data: item[:encrypted_content])]
  end

  #--
  #: (type: Symbol, id: String, ?text: String?, ?data: String?) -> Riffer::Messages::Assistant::ReasoningPart
  def build_reasoning_part(type:, id:, text: nil, data: nil)
    Riffer::Messages::Assistant::ReasoningPart.new(type: type, text: text, data: data, id: id, format: reasoning_format)
  end

  #--
  #: (Hash[Symbol, untyped], Riffer::Providers::_EventSink) -> void
  def execute_stream(params, yielder)
    state = { text: nil, tool_names: {}, finished: false } #: Hash[Symbol, untyped]
    decoder = Riffer::Wire::SSE.new

    client.post_stream(responses_path(params[:model], stream: true), request_body(params, stream: true)) do |chunk|
      decoder.feed(chunk) do |data, _event|
        # Some Responses-compatible gateways end the stream with a non-JSON [DONE] sentinel.
        next if data.start_with?("[DONE]")

        handle_stream_event(JSON.parse(data, symbolize_names: true), state: state, yielder: yielder)
      end
    end

    return if state[:finished]

    raise Riffer::IncompleteStreamError,
          "Responses stream ended without a response.completed, response.incomplete, or response.failed event"
  end

  #--
  #: (Hash[Symbol, untyped], state: Hash[Symbol, untyped], yielder: Riffer::Providers::_EventSink) -> void
  def handle_stream_event(event, state:, yielder:)
    case event[:type]
    when "response.output_item.added"
      handle_output_item_added_function_call(event, state: state) if event.dig(:item, :type) == "function_call"
    when "response.output_text.delta"
      handle_output_text_delta(event, state: state, yielder: yielder)
    when "response.reasoning_summary_text.delta"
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
      handle_output_item_done(event[:item], yielder: yielder)
    when "response.completed", "response.incomplete", "response.failed"
      state[:finished] = true
      handle_response_finished(event, state: state, yielder: yielder)
    when "error"
      raise Riffer::APIError.new("Responses stream error (#{event[:code]}): #{event[:message]}", body: event.to_json)
    end
  end

  #--
  #: (Hash[Symbol, untyped], state: Hash[Symbol, untyped]) -> void
  def handle_output_item_added_function_call(event, state:)
    item = event[:item]
    state[:tool_names][item[:id]] = decode_tool_name(item[:name], tools: @current_tools)
  end

  #--
  #: (Hash[Symbol, untyped], state: Hash[Symbol, untyped], yielder: Riffer::Providers::_EventSink) -> void
  def handle_output_text_delta(event, state:, yielder:)
    # << avoids += copying the whole buffer per delta (O(n^2)); safe because
    # nothing reads the buffer before the response finishes and TextDone takes it.
    state[:text] ||= +""
    state[:text] << event[:delta]
    yielder << Riffer::StreamEvents::TextDelta.new(event[:delta])
  end

  #--
  #: (Hash[Symbol, untyped], state: Hash[Symbol, untyped], yielder: Riffer::Providers::_EventSink) -> void
  def handle_function_call_arguments_delta(event, state:, yielder:)
    yielder << Riffer::StreamEvents::ToolCallDelta.new(
      item_id: event[:item_id],
      name: state[:tool_names][event[:item_id]],
      arguments_delta: event[:delta],
    )
  end

  #--
  #: (Hash[Symbol, untyped], yielder: Riffer::Providers::_EventSink) -> void
  def handle_output_item_done(item, yielder:)
    case item[:type]
    when "function_call" then handle_output_item_done_function_call(item, yielder: yielder)
    when "web_search_call" then handle_output_item_done_web_search(item, yielder: yielder)
    when "reasoning"
      build_reasoning_parts(item).each { |part| yielder << Riffer::StreamEvents::ReasoningDone.new(part) }
    end
  end

  # Emitted from the finished item rather than function_call_arguments.done, because only the
  # item's status marks a call cut off by max_output_tokens, whose arguments can't be run.
  #--
  #: (Hash[Symbol, untyped], yielder: Riffer::Providers::_EventSink) -> void
  def handle_output_item_done_function_call(item, yielder:)
    return if item[:status] == "incomplete"

    yielder << Riffer::StreamEvents::ToolCallDone.new(
      item_id: item[:id],
      call_id: item[:call_id],
      name: decode_tool_name(item[:name], tools: @current_tools),
      arguments: item[:arguments],
    )
  end

  #--
  #: (Hash[Symbol, untyped], state: Hash[Symbol, untyped], yielder: Riffer::Providers::_EventSink) -> void
  def handle_response_finished(event, state:, yielder:)
    yielder << Riffer::StreamEvents::TextDone.new(state[:text]) if state[:text]

    response = event[:response]
    return unless response

    yield_finish_reason(yielder, build_finish_reason(response), model: extract_model(response))

    usage = response[:usage]
    return unless usage

    yielder << Riffer::StreamEvents::TokenUsageDone.new(token_usage: build_token_usage(usage))
  end

  #--
  #: (Hash[Symbol, untyped], yielder: Riffer::Providers::_EventSink) -> void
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

  #--
  #: (singleton(Riffer::Tool)) -> Hash[Symbol, untyped]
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
