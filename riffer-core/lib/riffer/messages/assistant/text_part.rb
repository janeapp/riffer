# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Messages::Assistant::TextPart
  attr_reader :text #: String # @dynamic text

  # The provider's whole block as JSON, kept when it carries more than the text (e.g. Anthropic
  # +citations+), so the adapter that produced it can send it back unchanged.
  attr_reader :data #: String? # @dynamic data

  attr_reader :format #: String? # @dynamic format

  #--
  # @rbs part: Hash[Symbol, untyped] | Riffer::Messages::Assistant::TextPart
  # @rbs return: Riffer::Messages::Assistant::TextPart
  def self.from_hash(part)
    return part if part.is_a?(Riffer::Messages::Assistant::TextPart)

    new(part[:text].to_s, data: part[:data], format: part[:format])
  end

  #--
  # @rbs text: String
  # @rbs data: String?
  # @rbs format: String?
  # @rbs return: void
  def initialize(text, data: nil, format: nil)
    @text = text
    @data = data
    @format = format
  end

  #--
  # @rbs return: Hash[Symbol, untyped]
  def to_h
    { text: text, data: data, format: format }.compact
  end

  #--
  # @rbs other: untyped
  # @rbs return: bool
  def ==(other)
    other.is_a?(Riffer::Messages::Assistant::TextPart) && to_h == other.to_h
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
