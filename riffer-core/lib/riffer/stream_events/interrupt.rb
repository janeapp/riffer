# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::StreamEvents::Interrupt < Riffer::StreamEvents::Base
  attr_reader :reason #: (String | Symbol)? # @dynamic reason

  #--
  # @rbs reason: (String | Symbol)?
  # @rbs return: void
  def initialize(reason: nil)
    super(role: :system)
    @reason = reason
  end

  #--
  # @rbs return: Hash[Symbol, untyped]
  def to_h
    h = { role: @role, interrupt: true } #: Hash[Symbol, untyped]
    h[:reason] = @reason if @reason
    h
  end
end
