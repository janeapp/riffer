# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::StreamEvents::ToolCallDelta < Riffer::StreamEvents::Base
  attr_reader :item_id #: String # @dynamic item_id

  # Providers may send the name only on the first delta.
  attr_reader :name #: String? # @dynamic name

  attr_reader :arguments_delta #: String # @dynamic arguments_delta

  #--
  # @rbs item_id: String
  # @rbs arguments_delta: String
  # @rbs name: String?
  # @rbs role: Symbol
  # @rbs return: void
  def initialize(item_id:, arguments_delta:, name: nil, role: :assistant)
    super(role: role)
    @item_id = item_id
    @name = name
    @arguments_delta = arguments_delta
  end

  #--
  # @rbs return: Hash[Symbol, untyped]
  def to_h
    { role: @role, item_id: @item_id, name: @name, arguments_delta: @arguments_delta }.compact
  end
end
