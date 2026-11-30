# frozen_string_literal: true
# rbs_inline: enabled

require "json"

module Riffer::Providers::DeferredToolGateway
  extend self

  # From the history alone, never the agent's current deferred tools, so an earlier message goes out the same on
  # every request, even after its tool stops being deferred.
  #--
  #: (Array[Riffer::Messages::Base]) -> Array[Riffer::Messages::Base]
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

  #--
  #: (Array[Riffer::Messages::Base]) -> bool
  def used_in?(messages)
    messages.any? do |message|
      message.is_a?(Riffer::Messages::Tool) && (!loaded_by(message).empty? || refused?(message))
    end
  end

  #--
  #: (Array[Riffer::Messages::Assistant::TextPart | Riffer::Messages::Assistant::ReasoningPart | Riffer::Messages::Assistant::ToolCall | Riffer::Messages::Assistant::ServerToolPart], Array[singleton(Riffer::Tool)]) -> Array[Riffer::Messages::Assistant::TextPart | Riffer::Messages::Assistant::ReasoningPart | Riffer::Messages::Assistant::ToolCall | Riffer::Messages::Assistant::ServerToolPart]
  def unwrap_parts(parts, deferred_tools)
    return parts if deferred_tools.empty?

    parts.map { |part| part.is_a?(Riffer::Messages::Assistant::ToolCall) ? unwrap_tool_call(part, deferred_tools) : part }
  end

  # A gateway call without a string name and string arguments, or naming a tool that isn't deferred, stays a call to
  # the gateway, which is never one of the agent's tools, so the model gets an +:unknown_tool+ error result. A
  # deferred tool's call is either run once loaded or refused as not loaded, and both are wrapped again on the way
  # out, so unwrapping any other name would replay its arguments to the provider as they came, unparseable JSON
  # included.
  #--
  #: (Riffer::Messages::Assistant::ToolCall, Array[singleton(Riffer::Tool)]) -> Riffer::Messages::Assistant::ToolCall
  def unwrap_tool_call(tool_call, deferred_tools)
    return tool_call unless tool_call.name == Tool.name

    call = parse_gateway_arguments(tool_call.arguments)
    return tool_call unless call

    name, arguments = call
    # The model may name a loaded tool in the wire-safe form it sees on the agent's other tools.
    decoded = Riffer::Wire.decode_tool_name(name, tools: deferred_tools)
    return tool_call unless deferred_tools.any? { |tool| tool.name == decoded }

    Riffer::Messages::Assistant::ToolCall.new(call_id: tool_call.call_id, name: decoded, arguments: arguments)
  end

  #--
  #: (Riffer::Providers::_EventSink, Array[singleton(Riffer::Tool)]) -> Riffer::Providers::_EventSink
  def unwrapping_sink(sink, deferred_tools)
    deferred_tools.empty? ? sink : Sink.new(sink, deferred_tools: deferred_tools)
  end

  private

  #--
  #: (String) -> [String, String]?
  def parse_gateway_arguments(arguments)
    parsed = JSON.parse(arguments)
    return unless parsed.is_a?(Hash)

    name = parsed["name"]
    tool_arguments = parsed["arguments"]
    [name, tool_arguments] if name.is_a?(String) && tool_arguments.is_a?(String)
  rescue JSON::ParserError
    nil
  end

  # A call goes through the gateway once an earlier result has loaded its tool, and so does a call refused as not
  # loaded: a deferred tool is never in the tool list, so the model reached it through the gateway too.
  #--
  #: (Array[Riffer::Messages::Base]) -> Array[String]
  def gateway_call_ids(messages)
    tool_messages = messages.grep(Riffer::Messages::Tool) #: Array[Riffer::Messages::Tool]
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

  #--
  #: (Riffer::Messages::Tool) -> Array[Riffer::Messages::Tool::LoadedTool]
  def loaded_by(message)
    message.error? ? [] : message.loaded_tools
  end

  #--
  #: (Riffer::Messages::Tool) -> bool
  def refused?(message)
    message.error_type == :tool_not_loaded
  end

  #--
  #: (Riffer::Messages::Assistant, Array[String]) -> Riffer::Messages::Assistant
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
    )
  end

  #--
  #: (Riffer::Messages::Assistant::ToolCall, Array[String]) -> Riffer::Messages::Assistant::ToolCall
  def wrap_tool_call(tool_call, call_ids)
    return tool_call unless call_ids.include?(tool_call.call_id)

    Riffer::Messages::Assistant::ToolCall.new(
      call_id: tool_call.call_id,
      name: Tool.name,
      arguments: JSON.generate({ name: tool_call.name, arguments: tool_call.arguments }),
    )
  end

  # A gateway call's result is renamed along with its call, since Gemini sends the name with a function response
  # and rejects one that names no declared function.
  #--
  #: (Riffer::Messages::Tool, Array[String]) -> Riffer::Messages::Tool
  def wrap_tool_result(message, call_ids)
    loaded = loaded_by(message)
    gateway_call = call_ids.include?(message.tool_call_id)
    return message if loaded.empty? && !gateway_call

    Riffer::Messages::Tool.new(
      loaded.empty? ? message.content : [message.content, describe_loaded_tools(loaded)].reject(&:empty?).join("\n\n"),
      tool_call_id: message.tool_call_id,
      name: gateway_call ? Tool.name : message.name,
      id: message.id,
      error: message.error,
      error_type: message.error_type,
      loaded_tools: message.loaded_tools,
    )
  end

  # From the load's snapshot, not the tools' current definitions, and deterministic, so an earlier tool result reads
  # the same on every request even after a loaded tool's definition changes, and the prompt cache holds.
  #--
  #: (Array[Riffer::Messages::Tool::LoadedTool]) -> String
  def describe_loaded_tools(loaded_tools)
    [loaded_tools_header, JSON.generate(loaded_tools.map(&:to_h))].join("\n\n")
  end

  #--
  #: () -> String
  def loaded_tools_header
    "These tools are now loaded. They are not in your tool list, so calling one by its own name fails. Call each " \
      "one through the #{Tool.name} tool: set name to the tool's name exactly as written below, and set arguments " \
      "to a string holding its arguments as a JSON object that matches its parameters. Use \"{}\" as arguments for " \
      "a tool without parameters."
  end
end
