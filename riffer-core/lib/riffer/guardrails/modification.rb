# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Guardrails::Modification
  attr_reader :guardrail #: singleton(Riffer::Guardrail) # @dynamic guardrail
  attr_reader :phase #: Symbol # @dynamic phase
  attr_reader :message_indices #: Array[Integer] # @dynamic message_indices

  #--
  # @rbs guardrail: singleton(Riffer::Guardrail)
  # @rbs phase: Symbol
  # @rbs message_indices: Array[Integer]
  # @rbs return: void
  def initialize(guardrail:, phase:, message_indices:)
    @guardrail = guardrail
    @phase = phase
    @message_indices = message_indices
  end

  #--
  # @rbs return: Hash[Symbol, untyped]
  def to_h
    {
      guardrail: guardrail.name,
      phase: phase,
      message_indices: message_indices,
    }
  end
end
