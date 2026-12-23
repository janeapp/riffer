# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::StreamEvents::GuardrailTripwire < Riffer::StreamEvents::Base
  attr_reader :tripwire #: Riffer::Guardrails::Tripwire # @dynamic tripwire

  #--
  # @rbs tripwire: Riffer::Guardrails::Tripwire
  # @rbs role: Symbol
  # @rbs return: void
  def initialize(tripwire, role: :assistant)
    super(role: role)
    @tripwire = tripwire
  end

  #--
  # @rbs return: String
  def reason
    tripwire.reason
  end

  #--
  # @rbs return: Symbol
  def phase
    tripwire.phase
  end

  #--
  # @rbs return: singleton(Riffer::Guardrail)
  def guardrail
    tripwire.guardrail
  end

  #--
  # @rbs return: Hash[Symbol, untyped]
  def to_h
    {
      role: @role,
      tripwire: tripwire.to_h,
    }
  end
end
