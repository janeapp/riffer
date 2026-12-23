# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Params
  attr_reader :parameters #: Array[Riffer::Params::Param] # @dynamic parameters

  #--
  # @rbs return: void
  def initialize
    @parameters = []
  end

  # The inverse of +to_json_schema(strict: false)+. Raises Riffer::ArgumentError
  # on features outside the Params-expressible subset of JSON Schema.
  #--
  # @rbs schema: Hash[Symbol, untyped]
  # @rbs return: Riffer::Params
  def self.from_json_schema(schema)
    params = new
    properties = schema[:properties] || {}
    required = (schema[:required] || []).map(&:to_s)

    properties.each do |name, property_schema|
      params.parameters << Riffer::Params::Param.from_json_schema(
        name.to_sym, property_schema, required: required.include?(name.to_s),
      )
    end

    params
  end

  #--
  # @rbs (Symbol name, :any_of type, ?description: String?)
  #        { (Riffer::Params::AnyOf) [self: Riffer::Params::AnyOf] -> void } -> void
  # @rbs (Symbol name, :array type, of: :any_of, ?description: String?)
  #        { (Riffer::Params::AnyOf) [self: Riffer::Params::AnyOf] -> void } -> void
  # @rbs (Symbol name, Symbol type, ?description: String?, ?enum: Array[untyped]?, ?format: String?,
  #         ?of: (Symbol | Array[untyped])?)
  #        ?{ (Riffer::Params) [self: Riffer::Params] -> void } -> void
  def required(name, type, description: nil, enum: nil, format: nil, of: nil, &)
    add_param(name, type, required: true, description: description, enum: enum, format: format, of: of, &)
  end

  #--
  # @rbs (Symbol name, :any_of type, ?description: String?, ?default: untyped)
  #        { (Riffer::Params::AnyOf) [self: Riffer::Params::AnyOf] -> void } -> void
  # @rbs (Symbol name, :array type, of: :any_of, ?description: String?, ?default: untyped)
  #        { (Riffer::Params::AnyOf) [self: Riffer::Params::AnyOf] -> void } -> void
  # @rbs (Symbol name, Symbol type, ?description: String?, ?enum: Array[untyped]?, ?format: String?, ?default: untyped,
  #         ?of: (Symbol | Array[untyped])?)
  #        ?{ (Riffer::Params) [self: Riffer::Params] -> void } -> void
  def optional(name, type, description: nil, enum: nil, format: nil, default: nil, of: nil, &)
    add_param(name, type,
              required: false, description: description, enum: enum, format: format, default: default, of: of, &)
  end

  #--
  # @rbs arguments: Hash[Symbol, untyped]
  # @rbs return: Hash[Symbol, untyped]
  def validate(arguments)
    validated = {} #: Hash[Symbol, untyped]
    errors = [] #: Array[String]

    @parameters.each do |param|
      value = arguments[param.name]

      if value.nil? && param.required
        errors << "#{param.name} is required"
        next
      end

      if value.nil?
        validated[param.name] = param.default
        next
      end

      if (error = value_error(param, value))
        errors << "#{param.name} #{error}"
        next
      end

      value = validate_nested(param, value, errors)

      validated[param.name] = coerce_value(param.type, value)
    end

    raise Riffer::ValidationError, errors.join("; ") if errors.any?

    validated
  end

  #--
  # @rbs strict: bool
  # @rbs return: Hash[Symbol, untyped]
  def to_json_schema(strict: false)
    properties = {} #: Hash[String, untyped]
    required_params = [] #: Array[String]

    @parameters.each do |param|
      properties[param.name.to_s] = param.to_json_schema(strict: strict)
      # Providers enforcing strict structured output require every property in
      # +required+; strict mode makes optional ones nullable instead.
      required_params << param.name.to_s if strict || param.required
    end

    {
      type: "object",
      properties: properties,
      required: required_params,
      additionalProperties: false,
    }
  end

  private

  # Without this, +dup+ shares parameters, so defining one on either copy
  # would reach the other.
  #--
  # @rbs source: Riffer::Params
  # @rbs return: void
  def initialize_copy(source)
    super
    @parameters = source.parameters.map(&:dup)
  end

  #--
  # @rbs name: Symbol
  # @rbs type: Symbol
  # @rbs required: bool
  # @rbs description: String?
  # @rbs enum: Array[untyped]?
  # @rbs format: String?
  # @rbs of: (Symbol | Array[untyped])?
  # @rbs default: untyped
  # @rbs &: ?(untyped) [self: untyped] -> void
  # @rbs return: void
  def add_param(name, type, required:, description:, enum:, format:, of:, default: nil, &)
    Riffer::Params::Param.validate_type!(type, "type", Riffer::Params::Param::TYPES)
    of_type, dimensions = unwrap_of(of)
    of_types = dimensions == 1 ? Riffer::Params::Param::ITEM_TYPES : Riffer::Params::Param::PRIMITIVE_TYPES
    Riffer::Params::Param.validate_type!(of_type, "of:", of_types) if of_type
    raise Riffer::ArgumentError, "of: cannot be used with :any_of" if type == :any_of && of_type
    raise Riffer::ArgumentError, "of: can only be used with :array, got #{type.inspect}" if of_type && type != :array

    if type == :any_of || of_type == :any_of
      variants = build_variants(name, enum, &)
    else
      item_type = of_type
      nested = build_nested(type, item_type, enum, &)
    end
    @parameters << Riffer::Params::Param.new(
      name: name,
      type: type,
      required: required,
      description: description,
      enum: enum,
      format: format,
      default: default,
      item_type: item_type,
      dimensions: dimensions,
      nested_params: nested,
      variants: variants,
    )
  end

  #--
  # @rbs of: (Symbol | Array[untyped])?
  # @rbs dimensions: Integer
  # @rbs return: [Symbol?, Integer]
  def unwrap_of(of, dimensions = 1)
    return [of, dimensions] unless of.is_a?(Array)
    raise Riffer::ArgumentError, "of: must nest exactly one type, got #{of.inspect}" unless of.size == 1 && of.first

    unwrap_of(of.first, dimensions + 1)
  end

  #--
  # @rbs type: Symbol
  # @rbs of: Symbol?
  # @rbs enum: Array[untyped]?
  # @rbs &block: ?(Riffer::Params) [self: Riffer::Params] -> void
  # @rbs return: Riffer::Params?
  def build_nested(type, of, enum, &block)
    raise Riffer::ArgumentError, "cannot use both of: and a block" if of && block
    raise Riffer::ArgumentError, "enum: cannot be used with :object" if enum && type == :object
    raise Riffer::ArgumentError, "enum: with :array requires of:" if enum && type == :array && !of

    return nil if of
    return unless block
    unless %i[object array].include?(type)
      raise Riffer::ArgumentError, "block can only be used with :object or :array, got #{type.inspect}"
    end

    nested = Riffer::Params.new
    nested.instance_eval(&block)
    nested
  end

  #--
  # @rbs name: Symbol
  # @rbs enum: Array[untyped]?
  # @rbs &block: ?(Riffer::Params::AnyOf) [self: Riffer::Params::AnyOf] -> void
  # @rbs return: Array[Riffer::Params | Riffer::Params::Param]
  def build_variants(name, enum, &block)
    raise Riffer::ArgumentError, "enum: cannot be used with :any_of" if enum
    raise Riffer::ArgumentError, ":any_of requires a block defining its variants" unless block

    any_of = Riffer::Params::AnyOf.new(name)
    any_of.instance_eval(&block)
    raise Riffer::ArgumentError, ":any_of requires at least two variants" if any_of.variants.size < 2

    any_of.variants
  end

  #--
  # @rbs param: Riffer::Params::Param
  # @rbs value: untyped
  # @rbs return: String?
  def value_error(param, value)
    return "must be a #{param.type_name}" unless param.valid_type?(value)

    # A typed array's enum and format constrain its items, which validate_typed_array checks.
    return "must be one of: #{param.enum.join(', ')}" if param.enum && !param.item_type && !param.enum.include?(value)

    return unless param.format && !param.item_type && !Riffer::Params::Format.valid?(param.format, value)

    "must be a valid #{param.format}"
  end

  #--
  # @rbs param: Riffer::Params::Param
  # @rbs value: untyped
  # @rbs errors: Array[String]
  # @rbs return: untyped
  def validate_nested(param, value, errors)
    if param.type == :any_of
      validate_any_of(param, value, errors)
    elsif param.type == :object && param.nested_params
      validate_nested_hash(param, value, errors)
    elsif param.type == :array && param.nested_params
      validate_nested_array_of_objects(param, value, errors)
    elsif param.type == :array && param.variants
      validate_array_of_variants(param, value, errors)
    elsif param.type == :array && param.item_type
      validate_typed_array(param, value, errors)
    else
      value
    end
  end

  #--
  # @rbs param: Riffer::Params::Param
  # @rbs value: Hash[Symbol, untyped]
  # @rbs errors: Array[String]
  # @rbs return: Hash[Symbol, untyped]
  def validate_nested_hash(param, value, errors)
    nested = param.nested_params
    return value unless nested

    nested.validate(value)
  rescue Riffer::ValidationError => e
    e.message.split("; ").each do |msg|
      errors << "#{param.name}.#{msg}"
    end
    value
  end

  #--
  # @rbs param: Riffer::Params::Param
  # @rbs value: untyped
  # @rbs errors: Array[String]
  # @rbs path: String
  # @rbs return: untyped
  def validate_any_of(param, value, errors, path = param.name.to_s)
    variants = param.variants
    return value unless variants

    variant_errors = [] #: Array[String]
    variants.each.with_index(1) do |variant, number|
      if variant.is_a?(Riffer::Params::Param)
        error = value_error(variant, value)
        return coerce_value(variant.type, value) unless error

        variant_errors << "variant #{number} (#{error})"
        next
      end

      unless value.is_a?(Hash)
        variant_errors << "variant #{number} (must be a object)"
        next
      end

      validated = variant.validate(value)
      # Each variant's schema sets additionalProperties: false on every object
      # it declares, so a key outside this variant rules it out.
      unknown = undeclared_keys(value, validated)
      return validated if unknown.empty?

      variant_errors << "variant #{number} (#{unknown.map { |path| "#{path} is not allowed" }.join(', ')})"
    rescue Riffer::ValidationError => e
      # Enclosing params split errors on "; " to prefix their path, so one
      # variant's errors must not contain it.
      variant_errors << "variant #{number} (#{e.message.gsub('; ', ', ')})"
    end

    errors << "#{path} must match one of the variants: #{variant_errors.join(', ')}"
    value
  end

  #--
  # @rbs param: Riffer::Params::Param
  # @rbs value: Array[untyped]
  # @rbs errors: Array[String]
  # @rbs return: Array[untyped]
  def validate_array_of_variants(param, value, errors)
    variants = param.variants
    return value unless variants

    value.map.with_index do |item, i|
      item_path = "#{param.name}[#{i}]"
      unless Riffer::Params::Param.matches_variant_type?(variants, item)
        errors << "#{item_path} must be a #{Riffer::Params::Param.variant_type_name(variants)}"
        next item
      end

      validate_any_of(param, item, errors, item_path)
    end
  end

  # Validation drops keys a Params doesn't declare, at any depth, so they are
  # the keys in the input that are missing from the output.
  #--
  # @rbs value: untyped
  # @rbs validated: untyped
  # @rbs path: String?
  # @rbs return: Array[String]
  def undeclared_keys(value, validated, path = nil)
    case value
    when Hash
      value.flat_map do |key, child|
        key_path = [path, key].compact.join(".")
        validated.key?(key) ? undeclared_keys(child, validated[key], key_path) : [key_path]
      end
    when Array
      value.each_with_index.flat_map { |item, i| undeclared_keys(item, validated[i], "#{path}[#{i}]") }
    else
      []
    end
  end

  #--
  # @rbs param: Riffer::Params::Param
  # @rbs value: Array[untyped]
  # @rbs errors: Array[String]
  # @rbs return: Array[untyped]
  def validate_nested_array_of_objects(param, value, errors)
    nested = param.nested_params
    return value unless nested

    value.map.with_index do |item, i|
      unless item.is_a?(Hash)
        errors << "#{param.name}[#{i}] must be an object"
        next item
      end
      nested.validate(item)
    rescue Riffer::ValidationError => e
      e.message.split("; ").each do |msg|
        errors << "#{param.name}[#{i}].#{msg}"
      end
      item
    end
  end

  #--
  # @rbs param: Riffer::Params::Param
  # @rbs value: Array[untyped]
  # @rbs errors: Array[String]
  # @rbs path: String
  # @rbs dimensions: Integer
  # @rbs return: Array[untyped]
  def validate_typed_array(param, value, errors, path = param.name.to_s, dimensions = param.dimensions)
    item_type = param.item_type
    return value unless item_type

    value.map.with_index do |item, i|
      item_path = "#{path}[#{i}]"

      if dimensions > 1
        next validate_typed_array(param, item, errors, item_path, dimensions - 1) if item.is_a?(Array)

        errors << "#{item_path} must be an array"
        next item
      end

      unless Riffer::Params::Param.value_of_type?(item_type, item)
        errors << "#{item_path} must be a #{item_type.name}"
        next item
      end

      if param.enum && !param.enum.include?(item)
        errors << "#{item_path} must be one of: #{param.enum.join(', ')}"
        next item
      end

      if param.format && !Riffer::Params::Format.valid?(param.format, item)
        errors << "#{item_path} must be a valid #{param.format}"
        next item
      end

      coerce_value(item_type, item)
    end
  end

  #--
  # @rbs type: Symbol
  # @rbs value: untyped
  # @rbs return: untyped
  def coerce_value(type, value)
    # JSON Schema "number" accepts integers; callers shouldn't get a type that
    # depends on whether the model wrote a decimal point.
    return value.to_f if type == :number

    value
  end
end
