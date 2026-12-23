# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Messages::Assistant::ToolCall
  attr_reader :call_id #: String # @dynamic call_id

  attr_reader :name #: String # @dynamic name

  # JSON-encoded, exactly as the provider emitted them.
  attr_reader :arguments #: String # @dynamic arguments

  #--
  # @rbs call: Hash[Symbol, untyped] | Riffer::Messages::Assistant::ToolCall
  # @rbs return: Riffer::Messages::Assistant::ToolCall
  def self.from_hash(call)
    return call if call.is_a?(Riffer::Messages::Assistant::ToolCall)

    if call.values_at(:call_id, :name).any?(&:nil?)
      raise Riffer::ArgumentError, "Tool call hash must include :call_id and :name"
    end

    # A call without arguments can carry "", which a source that drops blank strings omits.
    new(call_id: call[:call_id], name: call[:name], arguments: call[:arguments] || "")
  end

  #--
  # @rbs call_id: String
  # @rbs name: String
  # @rbs arguments: String
  # @rbs return: void
  def initialize(call_id:, name:, arguments:)
    @call_id = call_id
    @name = name
    @arguments = arguments
  end

  #--
  # @rbs return: Hash[Symbol, untyped]
  def to_h
    { call_id: call_id, name: name, arguments: arguments }
  end

  #--
  # @rbs other: untyped
  # @rbs return: bool
  def ==(other)
    other.is_a?(Riffer::Messages::Assistant::ToolCall) && to_h == other.to_h
  end

  #--
  # @rbs other: untyped
  # @rbs return: bool
  def eql?(other)
    self == other
  end

  #--
  # @rbs return: Integer
  def hash
    to_h.hash
  end
end
