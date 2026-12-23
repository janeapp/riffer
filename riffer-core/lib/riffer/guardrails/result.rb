# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Guardrails::Result
  TYPES = %i[pass transform block].freeze #: Array[Symbol]

  attr_reader :type #: Symbol # @dynamic type
  attr_reader :data #: untyped # @dynamic data
  attr_reader :metadata #: Hash[Symbol, untyped]? # @dynamic metadata

  class << self
    #--
    # @rbs data: untyped
    # @rbs return: Riffer::Guardrails::Result
    def pass(data)
      new(:pass, data)
    end

    #--
    # @rbs data: untyped
    # @rbs return: Riffer::Guardrails::Result
    def transform(data)
      new(:transform, data)
    end

    #--
    # @rbs reason: String
    # @rbs metadata: Hash[Symbol, untyped]?
    # @rbs return: Riffer::Guardrails::Result
    def block(reason, metadata: nil)
      new(:block, reason, metadata: metadata)
    end
  end

  #--
  # @rbs type: Symbol
  # @rbs data: untyped
  # @rbs metadata: Hash[Symbol, untyped]?
  # @rbs return: void
  def initialize(type, data, metadata: nil)
    raise Riffer::ArgumentError, "Invalid result type: #{type}" unless TYPES.include?(type)

    @type = type
    @data = data
    @metadata = metadata
  end

  #--
  # @rbs return: bool
  def pass?
    type == :pass
  end

  #--
  # @rbs return: bool
  def transform?
    type == :transform
  end

  #--
  # @rbs return: bool
  def block?
    type == :block
  end
end
