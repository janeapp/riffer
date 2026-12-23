# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Config::Azure
  attr_reader :api_key #: String? # @dynamic api_key

  attr_reader :endpoint #: String? # @dynamic endpoint

  attr_accessor :client #: untyped # @dynamic client, client=

  #--
  # @rbs return: void
  def initialize
    @api_key = nil
    @endpoint = nil
    @client = nil
  end

  #--
  # @rbs value: untyped
  # @rbs return: void
  def api_key=(value)
    @api_key = Riffer::Helpers::Validate.optional_string(value, attribute: "api_key")
  end

  #--
  # @rbs value: untyped
  # @rbs return: void
  def endpoint=(value)
    @endpoint = Riffer::Helpers::Validate.optional_string(value, attribute: "endpoint")
  end
end
