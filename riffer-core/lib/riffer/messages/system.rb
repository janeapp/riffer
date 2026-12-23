# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Messages::System < Riffer::Messages::Base
  #--
  # @rbs msg: Hash[Symbol, untyped] | Riffer::Messages::System
  # @rbs return: Riffer::Messages::System
  def self.from_hash(msg)
    return msg if msg.is_a?(Riffer::Messages::System)

    # An empty prompt is "", which a source that drops blank strings omits.
    new(msg[:content] || "", id: msg[:id])
  end

  #--
  # @rbs return: Symbol
  def role
    :system
  end

  #--
  # @rbs other: Riffer::Messages::System
  # @rbs return: Riffer::Messages::System
  def +(other)
    self.class.new("#{content}\n\n#{other.content}")
  end
end
