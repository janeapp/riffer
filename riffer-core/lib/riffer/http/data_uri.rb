# frozen_string_literal: true
# rbs_inline: enabled

require "json"

# A base64 data URI that joins its prefix and data only when serialized, so
# Riffer::HTTP::JSONBody can send the data without copying it.
class Riffer::HTTP::DataURI
  attr_reader :prefix #: String # @dynamic prefix
  attr_reader :data #: String # @dynamic data

  # @rbs media_type: String
  # @rbs data: String
  # @rbs return: void
  def initialize(media_type:, data:)
    @prefix = "data:#{media_type};base64,"
    @data = data
  end

  # @rbs return: String
  def to_s
    "#{prefix}#{data}"
  end

  # ActiveSupport's encoder calls this instead of +to_json+.
  #
  # @rbs *: untyped
  # @rbs return: String
  def as_json(*)
    to_s
  end

  # @rbs state: untyped
  # @rbs return: String
  def to_json(state = nil)
    to_s.to_json(state)
  end
end
