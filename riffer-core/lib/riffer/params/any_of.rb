# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Params::AnyOf
  # @rbs @name: Symbol

  attr_reader :variants #: Array[Riffer::Params | Riffer::Params::Param] # @dynamic variants

  #--
  # @rbs name: Symbol
  # @rbs return: void
  def initialize(name)
    @name = name
    @variants = []
  end

  #--
  # @rbs type: Symbol?
  # @rbs description: String?
  # @rbs enum: Array[untyped]?
  # @rbs format: String?
  # @rbs &block: ?(Riffer::Params) [self: Riffer::Params] -> void
  # @rbs return: void
  def variant(type = nil, description: nil, enum: nil, format: nil, &block)
    if type
      raise Riffer::ArgumentError, "variant takes a type or a block, not both" if block

      @variants << primitive(type, description, enum, format)
    elsif block
      if description || enum || format
        raise Riffer::ArgumentError, "description:, enum: and format: only apply to a primitive variant"
      end

      params = Riffer::Params.new
      params.instance_eval(&block)
      @variants << params
    else
      raise Riffer::ArgumentError, "variant requires a type or a block defining its properties"
    end
  end

  private

  #--
  # @rbs type: Symbol
  # @rbs description: String?
  # @rbs enum: Array[untyped]?
  # @rbs format: String?
  # @rbs return: Riffer::Params::Param
  def primitive(type, description, enum, format)
    Riffer::Params::Param.validate_type!(type, "variant type", Riffer::Params::Param::PRIMITIVE_TYPES)
    Riffer::Params::Param.new(
      name: @name, type: type, required: true, description: description, enum: enum, format: format,
    )
  end
end
