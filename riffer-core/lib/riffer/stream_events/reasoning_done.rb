# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::StreamEvents::ReasoningDone < Riffer::StreamEvents::Base
  # +text+ is the concatenation of the preceding ReasoningDelta events.
  attr_reader :part #: Riffer::Messages::Assistant::ReasoningPart # @dynamic part

  #--
  # @rbs part: Riffer::Messages::Assistant::ReasoningPart
  # @rbs role: Symbol
  # @rbs return: void
  def initialize(part, role: :assistant)
    super(role: role)
    @part = part
  end

  #--
  # @rbs return: Hash[Symbol, untyped]
  def to_h
    { role: @role, part: part.to_h }
  end
end
