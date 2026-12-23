# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Deprecation::Event
  attr_reader :id #: Symbol # @dynamic id

  attr_reader :message #: String # @dynamic message

  attr_reader :location #: String? # @dynamic location

  #--
  # @rbs id: Symbol
  # @rbs message: String
  # @rbs location: String?
  # @rbs return: void
  def initialize(id:, message:, location:)
    @id = id
    @message = message
    @location = location
  end

  #--
  # @rbs return: String
  def to_s
    text = "riffer: [#{id}] #{message}"
    location ? "#{text} Called from #{location}." : text
  end
end
