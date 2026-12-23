# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Guardrails::Tripwire
  PHASES = Riffer::Guardrails::PHASES #: Array[Symbol]

  attr_reader :reason #: String # @dynamic reason

  attr_reader :guardrail #: singleton(Riffer::Guardrail) # @dynamic guardrail

  attr_reader :phase #: Symbol # @dynamic phase

  attr_reader :metadata #: Hash[Symbol, untyped]? # @dynamic metadata

  #--
  # @rbs reason: String
  # @rbs guardrail: singleton(Riffer::Guardrail)
  # @rbs phase: Symbol
  # @rbs metadata: Hash[Symbol, untyped]?
  # @rbs return: void
  def initialize(reason:, guardrail:, phase:, metadata: nil)
    raise Riffer::ArgumentError, "Invalid phase: #{phase}" unless PHASES.include?(phase)

    @reason = reason
    @guardrail = guardrail
    @phase = phase
    @metadata = metadata
  end

  #--
  # @rbs return: Hash[Symbol, untyped]
  def to_h
    {
      reason: reason,
      guardrail: guardrail.name,
      phase: phase,
      metadata: metadata,
    }
  end
end
