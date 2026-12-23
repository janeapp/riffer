# frozen_string_literal: true
# rbs_inline: enabled

require "json"

module Riffer::Tracing::Capture # :nodoc: all
  extend self

  #--
  # @rbs messages: Array[Riffer::Messages::Base]
  # @rbs return: String
  def input_messages(messages)
    JSON.generate(messages.filter_map { |message| convert_message(message) })
  end

  #--
  # @rbs messages: Array[Riffer::Messages::Base]
  # @rbs return: String?
  def system_instructions(messages)
    parts = messages.grep(Riffer::Messages::System).map { |message| text_part(message.content) }
    return nil if parts.empty?

    JSON.generate(parts)
  end

  #--
  # @rbs content: String?
  # @rbs tool_calls: Array[Riffer::Messages::Assistant::ToolCall]
  # @rbs finish_reason: Symbol?
  # @rbs return: String
  def output_messages(content:, tool_calls:, finish_reason:)
    message = { role: "assistant", parts: assistant_parts(content, tool_calls) } #: Hash[Symbol, untyped]
    message[:finish_reason] = finish_reason if finish_reason
    JSON.generate([message])
  end

  private

  #--
  # @rbs message: Riffer::Messages::Base
  # @rbs return: Hash[Symbol, untyped]?
  def convert_message(message)
    case message
    when Riffer::Messages::User
      parts = [text_part(message.content)] #: Array[Hash[Symbol, untyped]]
      parts.concat(message.files.map { |file| file_part(file) })
      { role: "user", parts: parts }
    when Riffer::Messages::Assistant
      { role: "assistant", parts: assistant_parts(message.content, message.tool_calls) }
    when Riffer::Messages::Tool
      { role: "tool", parts: [{ type: "tool_call_response", id: message.tool_call_id, response: message.content }] }
    end
  end

  #--
  # @rbs content: String?
  # @rbs tool_calls: Array[Riffer::Messages::Assistant::ToolCall]
  # @rbs return: Array[Hash[Symbol, untyped]]
  def assistant_parts(content, tool_calls)
    parts = [] #: Array[Hash[Symbol, untyped]]
    parts << text_part(content) if content && !content.empty?
    parts.concat(tool_calls.map { |tool_call| tool_call_part(tool_call) })
    parts
  end

  #--
  # @rbs content: String?
  # @rbs return: Hash[Symbol, untyped]
  def text_part(content)
    { type: "text", content: content }
  end

  #--
  # @rbs tool_call: Riffer::Messages::Assistant::ToolCall
  # @rbs return: Hash[Symbol, untyped]
  def tool_call_part(tool_call)
    { type: "tool_call", id: tool_call.call_id, name: tool_call.name, arguments: parse_arguments(tool_call.arguments) }
  end

  #--
  # @rbs file: Riffer::Messages::User::FilePart
  # @rbs return: Hash[Symbol, untyped]
  def file_part(file)
    # Metadata only: file bytes and URLs must never reach a span attribute.
    part = { type: "file", media_type: file.media_type } #: Hash[Symbol, untyped]
    part[:name] = file.filename if file.filename
    part
  end

  # Semconv's tool_call part carries arguments as a JSON object, so a string
  # would be double-encoded.
  #--
  # @rbs arguments: String
  # @rbs return: untyped
  def parse_arguments(arguments)
    JSON.parse(arguments)
  rescue JSON::ParserError
    arguments
  end
end
