# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Config::Files
  attr_reader :allow_downloads #: bool # @dynamic allow_downloads
  attr_reader :downloader #: untyped # @dynamic downloader

  #--
  # @rbs return: void
  def initialize
    @allow_downloads = false
    @downloader = Riffer::Files::Downloader.new
  end

  #--
  # @rbs value: untyped
  # @rbs return: void
  def allow_downloads=(value)
    @allow_downloads = Riffer::Helpers::Boolean.coerce(value, attribute: "allow_downloads")
  end

  #--
  # @rbs value: untyped
  # @rbs return: void
  def downloader=(value)
    raise Riffer::ArgumentError, "downloader must respond to #call" unless value.respond_to?(:call)

    @downloader = value
  end
end
