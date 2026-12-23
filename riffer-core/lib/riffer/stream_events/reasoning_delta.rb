# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::StreamEvents::ReasoningDelta < Riffer::StreamEvents::Base
  attr_reader :content #: String # @dynamic content

  #--
  # @rbs content: String
  # @rbs role: Symbol
  # @rbs return: void
  def initialize(content, role: :assistant)
    super(role: role)
    @content = content
  end

  #--
  # @rbs return: Hash[Symbol, untyped]
  def to_h
    { role: @role, content: @content }
  end
end
