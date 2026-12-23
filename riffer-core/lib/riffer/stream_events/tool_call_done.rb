# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::StreamEvents::ToolCallDone < Riffer::StreamEvents::Base
  attr_reader :item_id #: String # @dynamic item_id

  attr_reader :call_id #: String # @dynamic call_id

  attr_reader :name #: String # @dynamic name

  attr_reader :arguments #: String # @dynamic arguments

  #--
  # @rbs item_id: String
  # @rbs call_id: String
  # @rbs name: String
  # @rbs arguments: String
  # @rbs role: Symbol
  # @rbs return: void
  def initialize(item_id:, call_id:, name:, arguments:, role: :assistant)
    super(role: role)
    @item_id = item_id
    @call_id = call_id
    @name = name
    @arguments = arguments
  end

  #--
  # @rbs return: Hash[Symbol, untyped]
  def to_h
    { role: @role, item_id: @item_id, call_id: @call_id, name: @name, arguments: @arguments }
  end
end
