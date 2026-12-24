# frozen_string_literal: true
# rbs_inline: enabled

require "json"

class Riffer::Providers::AnthropicCompatible::MessagesAPI::Stream
  # @rbs @tools: Array[singleton(Riffer::Tool)]
  # @rbs @message: Hash[Symbol, untyped]
  # @rbs @partial_json: Hash[Integer, String]
  # @rbs @web_search_query: String?
  # @rbs @completed: bool

  # Each server tool has its own result type (web search run from code execution returns
  # +code_execution_tool_result+ blocks too), and the API rejects a server_tool_use sent back
  # without its result. +mcp_tool_result+ pairs with +mcp_tool_use+, which riffer drops, so
  # its result is dropped too.
  SERVER_TOOL_RESULT_TYPE = /\A(?!mcp_)\w+_tool_result\z/ #: Regexp

  # @rbs block: Hash[Symbol, untyped]
  # @rbs return: Riffer::Messages::Assistant::ReasoningPart?
  def self.reasoning_part(block)
    format = Riffer::Providers::AnthropicCompatible::MessagesAPI::REASONING_FORMAT

    case block[:type]
    when "thinking"
      Riffer::Messages::Assistant::ReasoningPart.new(
        type: :text,
        text: block[:thinking],
        signature: block[:signature],
        format: format,
      )
    when "redacted_thinking"
      Riffer::Messages::Assistant::ReasoningPart.new(type: :encrypted, data: block[:data], format: format)
    end
  end

  # @rbs block: Hash[Symbol, untyped]
  # @rbs return: Riffer::Messages::Assistant::ServerToolPart
  def self.server_tool_part(block)
    call = block[:type] == "server_tool_use"

    Riffer::Messages::Assistant::ServerToolPart.new(
      name: call ? block[:name] : block[:type].delete_suffix("_tool_result"),
      kind: call ? :call : :result,
      data: JSON.generate(block),
      id: call ? block[:id] : block[:tool_use_id],
      format: Riffer::Providers::AnthropicCompatible::MessagesAPI::REASONING_FORMAT,
    )
  end

  # @rbs tools: Array[singleton(Riffer::Tool)]
  # @rbs return: void
  def initialize(tools:)
    @tools = tools
    @message = { content: [] }
    @partial_json = {}
    @web_search_query = nil
    @completed = false
  end

  # Raises Riffer::APIError on a stream +error+ event.
  #
  # @rbs event: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs headers: Hash[String, String]
  # @rbs return: void
  def handle(event, yielder, headers: {})
    case event[:type]
    when "message_start" then start_message(event)
    when "content_block_start" then start_block(event)
    when "content_block_delta" then apply_delta(event, yielder)
    when "content_block_stop" then stop_block(event, yielder)
    when "message_delta" then apply_message_delta(event)
    when "message_stop" then @completed = true
    when "error" then raise_stream_error(event, headers)
    end
  end

  # The caller reads the text, finish reason and usage from here, since one turn
  # can take several streams.
  #
  # @rbs return: Hash[Symbol, untyped]
  def finish!
    raise Riffer::IncompleteStreamError, "Messages stream ended without a message_stop event" unless @completed

    @message
  end

  private

  # @rbs event: Hash[Symbol, untyped]
  # @rbs return: void
  def start_message(event)
    content = [] #: Array[Hash[Symbol, untyped]]
    @message = event[:message].merge(content: content)
  end

  # @rbs event: Hash[Symbol, untyped]
  # @rbs return: void
  def start_block(event)
    index = event[:index]
    block = event[:content_block].dup
    @message[:content][index] = block

    case block[:type]
    when "text" then block[:text] = +block[:text].to_s
    when "thinking"
      block[:thinking] = +block[:thinking].to_s
      block[:signature] = block[:signature].to_s
    end
  end

  # @rbs event: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs return: void
  def apply_delta(event, yielder)
    index = event[:index]
    block = @message[:content][index]
    delta = event[:delta]

    case delta[:type]
    when "text_delta"
      block[:text] << delta[:text]
      yielder << Riffer::StreamEvents::TextDelta.new(delta[:text])
    when "input_json_delta"
      (@partial_json[index] ||= +"") << delta[:partial_json]
      # server_tool_use input (web search) is not a riffer tool call.
      return unless block[:type] == "tool_use"

      yielder << Riffer::StreamEvents::ToolCallDelta.new(
        item_id: block[:id],
        name: Riffer::Wire.decode_tool_name(block[:name], tools: @tools),
        arguments_delta: delta[:partial_json],
      )
    when "thinking_delta"
      # While Claude thinks, the API sends empty deltas to keep the connection open.
      return if delta[:thinking].empty?

      block[:thinking] << delta[:thinking]
      yielder << Riffer::StreamEvents::ReasoningDelta.new(delta[:thinking])
    when "signature_delta"
      block[:signature] = delta[:signature]
    end
  end

  # @rbs event: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs return: void
  def stop_block(event, yielder)
    index = event[:index]
    block = @message[:content][index]

    case block[:type]
    when "tool_use"
      raw = @partial_json.delete(index).to_s
      input = parse_input(raw)
      block[:input] = input if input
      yielder << Riffer::StreamEvents::ToolCallDone.new(
        item_id: block[:id],
        call_id: block[:id],
        name: Riffer::Wire.decode_tool_name(block[:name], tools: @tools),
        arguments: input ? input.to_json : raw,
      )
    when "thinking", "redacted_thinking"
      part = self.class.reasoning_part(block) #: Riffer::Messages::Assistant::ReasoningPart
      yielder << Riffer::StreamEvents::ReasoningDone.new(part)
    when "server_tool_use"
      block[:input] = parse_input(@partial_json.delete(index).to_s) || {}
      yielder << Riffer::StreamEvents::ServerToolDone.new(self.class.server_tool_part(block))
      return unless block[:name] == "web_search"

      @web_search_query = block[:input]["query"]
      yielder << Riffer::StreamEvents::WebSearchStatus.new("searching", query: @web_search_query)
    when SERVER_TOOL_RESULT_TYPE
      yielder << Riffer::StreamEvents::ServerToolDone.new(self.class.server_tool_part(block))
      return unless block[:type] == "web_search_tool_result"

      yielder << Riffer::StreamEvents::WebSearchDone.new(@web_search_query || "", sources: web_search_sources(block))
      @web_search_query = nil
    end
  end

  # @rbs event: Hash[Symbol, untyped]
  # @rbs return: void
  def apply_message_delta(event)
    @message.merge!(event[:delta] || {})
    usage = event[:usage]
    # Usage counts are cumulative; a field the delta omits keeps its start value.
    @message[:usage] = (@message[:usage] || {}).merge(usage.compact) if usage
  end

  # @rbs event: Hash[Symbol, untyped]
  # @rbs headers: Hash[String, String]
  # @rbs return: void
  def raise_stream_error(event, headers)
    error = event[:error] || {}
    message = "Messages stream error (#{error[:type]}): #{error[:message]}"
    raise Riffer::APIError.new(message, body: event.to_json, headers: headers)
  end

  # A response cut off by max_tokens can end a block mid-input, leaving JSON
  # that does not parse.
  #
  # @rbs raw: String
  # @rbs return: Hash[String, untyped]?
  def parse_input(raw)
    return {} if raw.empty?

    JSON.parse(raw)
  rescue JSON::ParserError
    nil
  end

  # @rbs block: Hash[Symbol, untyped]
  # @rbs return: Array[Hash[Symbol, String?]]
  def web_search_sources(block)
    content = block[:content]
    # An error result carries an object, not a list, as its content.
    return [] unless content.is_a?(Array)

    content.filter_map do |item|
      { title: item[:title], url: item[:url] } if item[:type] == "web_search_result"
    end
  end
end
