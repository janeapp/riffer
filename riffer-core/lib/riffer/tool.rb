# frozen_string_literal: true
# rbs_inline: enabled

require "timeout"

class Riffer::Tool
  extend Riffer::Registrable

  # @rbs self.@description: String?
  # @rbs self.@identifier: String?
  # @rbs self.@timeout: (Integer | Float)?
  # @rbs self.@params_builder: Riffer::Params?

  DEFAULT_TIMEOUT = 10 #: Integer

  class << self
    #--
    # @rbs value: String?
    # @rbs return: String?
    def description(value = nil)
      return @description if value.nil?

      @description = value.to_s
    end

    #--
    # @rbs value: String?
    # @rbs return: String
    def identifier(value = nil)
      return @identifier || Riffer::Helpers::Identifier.for(self) if value.nil?

      @identifier = value.to_s
    end

    #--
    # @rbs value: String?
    # @rbs return: String
    def name(value = nil)
      return identifier(value) if value

      identifier
    end

    #--
    # @rbs value: (Integer | Float)?
    # @rbs return: Integer | Float
    def timeout(value = nil)
      return @timeout || DEFAULT_TIMEOUT if value.nil?

      @timeout = value.to_f
    end

    #--
    # @rbs &block: ?(Riffer::Params) [self: Riffer::Params] -> void
    # @rbs return: Riffer::Params?
    def params(&block)
      return @params_builder if block.nil?

      builder = Riffer::Params.new
      builder.instance_eval(&block)
      @params_builder = builder
    end

    #--
    # @rbs strict: bool
    # @rbs return: Hash[Symbol, untyped]
    def parameters_schema(strict: false)
      @params_builder&.to_json_schema(strict: strict) || empty_schema
    end

    # A tool shell restored from a raw schema returns false; see Riffer::Agent::Serializer.
    #--
    # @rbs return: bool
    def strict_schema? # :nodoc:
      true
    end

    #--
    # @rbs strict: bool
    # @rbs return: Hash[Symbol, untyped]
    def to_tool_schema(strict: false)
      {
        name: name,
        description: description,
        parameters_schema: parameters_schema(strict: strict),
      }
    end

    #--
    # @rbs return: true
    def validate_as_tool!
      if description.nil? || description.to_s.strip.empty?
        raise Riffer::InvalidToolsError,
              "#{self} must define a description"
      end
      if identifier.nil? || identifier.to_s.strip.empty?
        raise Riffer::InvalidToolsError,
              "#{self} must have an identifier"
      end

      true
    end

    private

    def empty_schema # :nodoc:
      properties = {} #: Hash[Symbol, untyped]
      required = [] #: Array[untyped]
      { type: "object", properties: properties, required: required, additionalProperties: false }
    end
  end

  #--
  # @rbs context: Riffer::Agent::Context?
  # @rbs **kwargs: untyped
  # @rbs return: Riffer::Tools::Response
  def call(context:, **kwargs)
    raise NotImplementedError, "#{self.class} must implement #call"
  end

  #--
  # @rbs *results: untyped
  # @rbs token_usage: Riffer::Providers::TokenUsage?
  # @rbs **pairs: untyped
  # @rbs return: Riffer::Tools::Response
  def text(*results, token_usage: nil, **pairs)
    Riffer::Tools::Response.text(*results, token_usage: token_usage, **pairs)
  end

  #--
  # @rbs *results: untyped
  # @rbs token_usage: Riffer::Providers::TokenUsage?
  # @rbs **pairs: untyped
  # @rbs return: Riffer::Tools::Response
  def json(*results, token_usage: nil, **pairs)
    Riffer::Tools::Response.json(*results, token_usage: token_usage, **pairs)
  end

  #--
  # @rbs tools: Array[singleton(Riffer::Tool)]
  # @rbs token_usage: Riffer::Providers::TokenUsage?
  # @rbs return: Riffer::Tools::Response
  def load_tools(tools, token_usage: nil)
    Riffer::Tools::Response.load_tools(tools, token_usage: token_usage)
  end

  #--
  # @rbs message: String
  # @rbs type: Symbol
  # @rbs token_usage: Riffer::Providers::TokenUsage?
  # @rbs return: Riffer::Tools::Response
  def error(message, type: :execution_error, token_usage: nil)
    Riffer::Tools::Response.error(message, type: type, token_usage: token_usage)
  end

  #--
  # @rbs context: Riffer::Agent::Context?
  # @rbs **kwargs: untyped
  # @rbs return: Riffer::Tools::Response
  def call_with_validation(context:, **kwargs)
    params_builder = self.class.params

    begin
      validated_args = params_builder ? params_builder.validate(kwargs) : kwargs
    rescue Riffer::ValidationError => e
      return Riffer::Tools::Response.error(e.message, type: :validation_error)
    end

    result = Timeout.timeout(self.class.timeout, Riffer::TimeoutError) do
      call(context: context, **validated_args) #: untyped
    end

    unless result.is_a?(Riffer::Tools::Response)
      raise Riffer::Error, "#{self.class} must return a Riffer::Tools::Response from #call"
    end

    result
  rescue Riffer::TimeoutError
    Riffer::Tools::Response.error(
      "Tool execution timed out after #{self.class.timeout} seconds",
      type: :timeout_error,
    )
  rescue Riffer::ToolExecutionError => e
    Riffer::Tools::Response.error(e.message, type: :execution_error)
  # Anything outside StandardError — an unimplemented #call above all — still
  # propagates: a broken tool is a broken deploy, not a bad request.
  rescue StandardError => e
    Riffer::Tools::Response.error(
      "Error executing tool: #{e.class}: #{e.message}",
      type: :unhandled_error,
      exception: e,
    )
  end
end
