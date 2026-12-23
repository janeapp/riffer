# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::StreamEvents::ToolExecutionStart < Riffer::StreamEvents::Base
  attr_reader :call_id #: String # @dynamic call_id

  attr_reader :name #: String # @dynamic name

  attr_reader :arguments #: String # @dynamic arguments

  #--
  # @rbs call_id: String
  # @rbs name: String
  # @rbs arguments: String
  # @rbs role: Symbol
  # @rbs return: void
  def initialize(call_id:, name:, arguments:, role: :tool)
    super(role: role)
    @call_id = call_id
    @name = name
    @arguments = arguments
  end

  #--
  # @rbs return: Hash[Symbol, untyped]
  def to_h
    { role: @role, call_id: @call_id, name: @name, arguments: @arguments }
  end
end
