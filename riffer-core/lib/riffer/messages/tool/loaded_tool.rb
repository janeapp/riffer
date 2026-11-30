# frozen_string_literal: true
# rbs_inline: enabled

require "json"

# A deferred tool's definition as it was when a tool result loaded it.
class Riffer::Messages::Tool::LoadedTool
  attr_reader :name #: String # @dynamic name

  attr_reader :description #: String? # @dynamic description

  attr_reader :parameters #: Hash[Symbol, untyped] # @dynamic parameters

  #--
  #: (singleton(Riffer::Tool)) -> Riffer::Messages::Tool::LoadedTool
  def self.from_tool(tool)
    # The JSON round trip gives the schema the symbol keys a restored snapshot has, so the two compare equal.
    parameters = JSON.parse(JSON.generate(tool.parameters_schema), symbolize_names: true)
    new(name: tool.name, description: tool.description, parameters: parameters)
  end

  #--
  #: ((Hash[Symbol, untyped] | Riffer::Messages::Tool::LoadedTool)) -> Riffer::Messages::Tool::LoadedTool
  def self.from_hash(loaded_tool)
    return loaded_tool if loaded_tool.is_a?(Riffer::Messages::Tool::LoadedTool)

    if loaded_tool.values_at(:name, :parameters).any?(&:nil?)
      raise Riffer::ArgumentError, "Loaded tool hash must include :name and :parameters"
    end

    new(name: loaded_tool[:name], description: loaded_tool[:description], parameters: loaded_tool[:parameters])
  end

  #--
  #: (name: String, description: String?, parameters: Hash[Symbol, untyped]) -> void
  def initialize(name:, description:, parameters:)
    @name = name
    @description = description
    @parameters = parameters
  end

  #--
  #: () -> Hash[Symbol, untyped]
  def to_h
    { name: name, description: description, parameters: parameters }
  end

  #--
  #: (untyped) -> bool
  def ==(other)
    other.is_a?(Riffer::Messages::Tool::LoadedTool) && to_h == other.to_h
  end

  #--
  #: (untyped) -> bool
  def eql?(other)
    self == other
  end

  #--
  #: () -> Integer
  def hash
    to_h.hash
  end
end
