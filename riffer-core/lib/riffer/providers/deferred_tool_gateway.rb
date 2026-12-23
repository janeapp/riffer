# frozen_string_literal: true
# rbs_inline: enabled

require "json"

module Riffer::Providers::DeferredToolGateway
  extend self

  # @rbs messages: Array[Riffer::Messages::Base]
  # @rbs return: Array[Riffer::Messages::Base]
  def wrap_messages(messages)
    call_ids = gateway_call_ids(messages)
    messages.map do |message|
      case message
      when Riffer::Messages::Assistant then wrap_assistant(message, call_ids)
      when Riffer::Messages::Tool then wrap_tool_result(message, call_ids)
      else message
      end
    end
  end

  # @rbs messages: Array[Riffer::Messages::Base]
  # @rbs return: bool
  def used_in?(messages)
    messages.any? do |message|
      message.is_a?(Riffer::Messages::Tool) && (!loaded_by(message).empty? || refused?(message))
    end
  end

  # @rbs parts: Array[Riffer::Messages::Assistant::TextPart
  #    | Riffer::Messages::Assistant::ReasoningPart
  #    | Riffer::Messages::Assistant::ToolCall
  #    | Riffer::Messages::Assistant::ServerToolPart]
  # @rbs deferred_tools: Array[singleton(Riffer::Tool)]
  # @rbs tools: Array[singleton(Riffer::Tool)]
  # @rbs return: Array[Riffer::Messages::Assistant::TextPart
  #    | Riffer::Messages::Assistant::ReasoningPart
  #    | Riffer::Messages::Assistant::ToolCall
  #    | Riffer::Messages::Assistant::ServerToolPart]
  def unwrap_parts(parts, deferred_tools, tools: [])
    return parts if deferred_tools.empty?

    parts.map do |part|
      next part unless part.is_a?(Riffer::Messages::Assistant::ToolCall)

      unwrap_tool_call(part, deferred_tools, tools: tools)
    end
  end

  # @rbs tool_call: Riffer::Messages::Assistant::ToolCall
  # @rbs deferred_tools: Array[singleton(Riffer::Tool)]
  # @rbs tools: Array[singleton(Riffer::Tool)]
  # @rbs return: Riffer::Messages::Assistant::ToolCall
  def unwrap_tool_call(tool_call, deferred_tools, tools: [])
    return decode_direct_call(tool_call, deferred_tools, tools) unless tool_call.name == Tool.name

    call = parse_gateway_arguments(tool_call.arguments)
    return tool_call unless call

    name, arguments = call
    # The model may name a loaded tool in the wire-safe form it sees on the agent's other tools.
    decoded = Riffer::Wire.decode_tool_name(name, tools: deferred_tools)
    # Only a deferred tool's call is wrapped again on the way out, so unwrapping any other name would replay its
    # arguments to the provider as they came, unparseable JSON included.
    return tool_call unless deferred_tools.any? { |tool| tool.name == decoded }

    Riffer::Messages::Assistant::ToolCall.new(call_id: tool_call.call_id, name: decoded, arguments: arguments)
  end

  # @rbs wire_name: String
  # @rbs deferred_tools: Array[singleton(Riffer::Tool)]
  # @rbs tools: Array[singleton(Riffer::Tool)]
  # @rbs return: String
  def decode_direct_name(wire_name, deferred_tools, tools)
    # The provider can't decode a deferred tool's name, since its request leaves those tools out. Its own tools come
    # first, so a call to one keeps its name when a deferred tool has the same wire name.
    Riffer::Wire.decode_tool_name(wire_name, tools: tools + deferred_tools)
  end

  # @rbs sink: Riffer::Providers::_EventSink
  # @rbs deferred_tools: Array[singleton(Riffer::Tool)]
  # @rbs tools: Array[singleton(Riffer::Tool)]
  # @rbs return: Riffer::Providers::_EventSink
  def unwrapping_sink(sink, deferred_tools, tools: [])
    deferred_tools.empty? ? sink : Sink.new(sink, deferred_tools: deferred_tools, tools: tools)
  end

  private

  # @rbs tool_call: Riffer::Messages::Assistant::ToolCall
  # @rbs deferred_tools: Array[singleton(Riffer::Tool)]
  # @rbs tools: Array[singleton(Riffer::Tool)]
  # @rbs return: Riffer::Messages::Assistant::ToolCall
  def decode_direct_call(tool_call, deferred_tools, tools)
    name = decode_direct_name(tool_call.name, deferred_tools, tools)
    return tool_call if name == tool_call.name

    Riffer::Messages::Assistant::ToolCall.new(call_id: tool_call.call_id, name: name, arguments: tool_call.arguments)
  end

  # @rbs arguments: String
  # @rbs return: [String, String]?
  def parse_gateway_arguments(arguments)
    parsed = JSON.parse(arguments)
    return unless parsed.is_a?(Hash)

    name = parsed["name"]
    tool_arguments = parsed["arguments"]
    [name, tool_arguments] if name.is_a?(String) && tool_arguments.is_a?(String)
  rescue JSON::ParserError
    nil
  end

  # @rbs messages: Array[Riffer::Messages::Base]
  # @rbs return: Array[String]
  def gateway_call_ids(messages)
    tool_messages = messages.grep(Riffer::Messages::Tool) #: Array[Riffer::Messages::Tool]
    # A deferred tool is never in the tool list, so the model reached a refused call through the gateway too.
    refused_ids = tool_messages.select { |message| refused?(message) }.map(&:tool_call_id)
    initial = [[], refused_ids] #: [Array[String], Array[String]]
    _, call_ids = messages.reduce(initial) do |(loaded_names, ids), message|
      case message
      when Riffer::Messages::Assistant
        [loaded_names, ids | message.tool_calls.select { |call| loaded_names.include?(call.name) }.map(&:call_id)]
      when Riffer::Messages::Tool then [loaded_names | loaded_by(message).map(&:name), ids]
      else [loaded_names, ids]
      end
    end
    call_ids
  end

  # @rbs message: Riffer::Messages::Tool
  # @rbs return: Array[Riffer::Messages::Tool::LoadedTool]
  def loaded_by(message)
    message.error? ? [] : message.loaded_tools
  end

  # @rbs message: Riffer::Messages::Tool
  # @rbs return: bool
  def refused?(message)
    message.error_type == :tool_not_loaded
  end

  # @rbs message: Riffer::Messages::Assistant
  # @rbs call_ids: Array[String]
  # @rbs return: Riffer::Messages::Assistant
  def wrap_assistant(message, call_ids)
    return message if message.tool_calls.none? { |tool_call| call_ids.include?(tool_call.call_id) }

    Riffer::Messages::Assistant.new(
      id: message.id,
      parts: message.parts.map do |part|
        part.is_a?(Riffer::Messages::Assistant::ToolCall) ? wrap_tool_call(part, call_ids) : part
      end,
      token_usage: message.token_usage,
      structured_output: message.structured_output,
      finish_reason: message.finish_reason,
      finish_reason_raw: message.finish_reason_raw,
      provider_metadata: message.provider_metadata,
      model: message.model,
    )
  end

  # @rbs tool_call: Riffer::Messages::Assistant::ToolCall
  # @rbs call_ids: Array[String]
  # @rbs return: Riffer::Messages::Assistant::ToolCall
  def wrap_tool_call(tool_call, call_ids)
    return tool_call unless call_ids.include?(tool_call.call_id)

    Riffer::Messages::Assistant::ToolCall.new(
      call_id: tool_call.call_id,
      name: Tool.name,
      arguments: JSON.generate({ name: tool_call.name, arguments: tool_call.arguments }),
    )
  end

  # @rbs message: Riffer::Messages::Tool
  # @rbs call_ids: Array[String]
  # @rbs return: Riffer::Messages::Tool
  def wrap_tool_result(message, call_ids)
    loaded = loaded_by(message)
    gateway_call = call_ids.include?(message.tool_call_id)
    return message if loaded.empty? && !gateway_call

    Riffer::Messages::Tool.new(
      loaded.empty? ? message.content : [message.content, describe_loaded_tools(loaded)].reject(&:empty?).join("\n\n"),
      tool_call_id: message.tool_call_id,
      # Gemini sends the name with a function response and rejects one that names no declared function.
      name: gateway_call ? Tool.name : message.name,
      id: message.id,
      error: message.error,
      error_type: message.error_type,
      loaded_tools: message.loaded_tools,
    )
  end

  # @rbs loaded_tools: Array[Riffer::Messages::Tool::LoadedTool]
  # @rbs return: String
  def describe_loaded_tools(loaded_tools)
    # Rendered again on every request, so it must come out the same each time for the prompt cache to hold.
    [loaded_tools_header, JSON.generate(loaded_tools.map(&:to_h))].join("\n\n")
  end

  # @rbs return: String
  def loaded_tools_header
    "These tools are now loaded. They are not in your tool list, so calling one by its own name fails. Call each " \
      "one through the #{Tool.name} tool: set name to the tool's name exactly as written below, and set arguments " \
      "to a string holding its arguments as a JSON object that matches its parameters. Use \"{}\" as arguments for " \
      "a tool without parameters."
  end
end
