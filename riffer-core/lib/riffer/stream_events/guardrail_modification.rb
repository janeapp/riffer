# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::StreamEvents::GuardrailModification < Riffer::StreamEvents::Base
  attr_reader :modification #: Riffer::Guardrails::Modification # @dynamic modification

  #--
  # @rbs modification: Riffer::Guardrails::Modification
  # @rbs role: Symbol
  # @rbs return: void
  def initialize(modification, role: :assistant)
    super(role: role)
    @modification = modification
  end

  #--
  # @rbs return: singleton(Riffer::Guardrail)
  def guardrail = modification.guardrail

  #--
  # @rbs return: Symbol
  def phase = modification.phase

  #--
  # @rbs return: Array[Integer]
  def message_indices = modification.message_indices

  #--
  # @rbs return: Hash[Symbol, untyped]
  def to_h
    { role: @role, modification: modification.to_h }
  end
end
