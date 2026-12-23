# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Agent::StructuredOutput::Result
  attr_reader :object #: Hash[Symbol, untyped]? # @dynamic object
  attr_reader :error #: String? # @dynamic error

  attr_reader :json #: String? # @dynamic json

  #--
  # @rbs object: Hash[Symbol, untyped]?
  # @rbs error: String?
  # @rbs json: String?
  # @rbs return: void
  def initialize(object: nil, error: nil, json: nil)
    @object = object
    @error = error
    @json = json
  end

  #--
  # @rbs return: bool
  def success? = @error.nil?

  #--
  # @rbs return: bool
  def failure? = !success?
end
