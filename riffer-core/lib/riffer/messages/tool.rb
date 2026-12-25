# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Messages::Tool < Riffer::Messages::Base
  # @rbs msg: Hash[Symbol, untyped] | Riffer::Messages::Tool
  # @rbs return: Riffer::Messages::Tool
  def self.from_hash(msg)
    return msg if msg.is_a?(Riffer::Messages::Tool)

    if msg.values_at(:tool_call_id, :name).any?(&:nil?)
      raise Riffer::ArgumentError, "Tool message hash must include :tool_call_id and :name"
    end

    # An empty result is "", which a source that drops blank strings omits.
    new(
      msg[:content] || "",
      id: msg[:id],
      tool_call_id: msg[:tool_call_id],
      name: msg[:name],
      error: msg[:error],
      error_type: msg[:error_type]&.to_sym,
      loaded_tools: (msg[:loaded_tools] || []).map { |entry| Riffer::Messages::Tool::LoadedTool.from_hash(entry) },
      token_usage: msg[:token_usage] && Riffer::Providers::TokenUsage.from_hash(msg[:token_usage]),
    )
  end

  attr_reader :tool_call_id #: String # @dynamic tool_call_id
  attr_reader :name #: String # @dynamic name
  attr_reader :error #: String? # @dynamic error
  attr_reader :error_type #: Symbol? # @dynamic error_type
  attr_reader :loaded_tools #: Array[Riffer::Messages::Tool::LoadedTool] # @dynamic loaded_tools
  attr_reader :token_usage #: Riffer::Providers::TokenUsage? # @dynamic token_usage

  # @rbs content: String
  # @rbs tool_call_id: String
  # @rbs name: String
  # @rbs id: String?
  # @rbs error: String?
  # @rbs error_type: Symbol?
  # @rbs loaded_tools: Array[Riffer::Messages::Tool::LoadedTool]
  # @rbs token_usage: Riffer::Providers::TokenUsage?
  # @rbs return: void
  def initialize(
    content,
    tool_call_id:,
    name:,
    id: nil,
    error: nil,
    error_type: nil,
    loaded_tools: [],
    token_usage: nil
  )
    super(content, id: id)
    @tool_call_id = tool_call_id
    @name = name
    @error = error
    @error_type = error_type
    @loaded_tools = loaded_tools
    @token_usage = token_usage
  end

  # @rbs return: bool
  def error?
    !@error.nil?
  end

  # @rbs return: Symbol
  def role
    :tool
  end

  # @rbs return: Hash[Symbol, untyped]
  def to_h
    hash = { role: role, content: content, tool_call_id: tool_call_id, name: name } #: Hash[Symbol, untyped]
    hash[:type] = self.class.identifier if self.class.identifier
    hash[:id] = id if id
    if error?
      hash[:error] = error
      hash[:error_type] = error_type
    end
    hash[:loaded_tools] = loaded_tools.map(&:to_h) unless loaded_tools.empty?
    hash[:token_usage] = token_usage.to_h if token_usage
    hash
  end
end
