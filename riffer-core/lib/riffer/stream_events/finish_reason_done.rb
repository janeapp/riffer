# frozen_string_literal: true
# rbs_inline: enabled

# No ordering guarantee relative to TokenUsageDone.
class Riffer::StreamEvents::FinishReasonDone < Riffer::StreamEvents::Base
  attr_reader :finish_reason #: Symbol # @dynamic finish_reason

  attr_reader :raw_finish_reason #: String? # @dynamic raw_finish_reason

  # The id the provider reported for the model that answered; nil when it reports none.
  attr_reader :model #: String? # @dynamic model

  #--
  # @rbs finish_reason: Symbol
  # @rbs raw_finish_reason: String?
  # @rbs model: String?
  # @rbs role: Symbol
  # @rbs return: void
  def initialize(finish_reason:, raw_finish_reason: nil, model: nil, role: :assistant)
    unless Riffer::Providers::FinishReason::VALUES.include?(finish_reason)
      values = Riffer::Providers::FinishReason::VALUES.inspect
      raise Riffer::ArgumentError, "finish_reason must be one of #{values}, got #{finish_reason.inspect}"
    end

    super(role: role)
    @finish_reason = finish_reason
    @raw_finish_reason = raw_finish_reason
    @model = model
  end

  #--
  # @rbs return: Hash[Symbol, untyped]
  def to_h
    hash = { role: @role, finish_reason: @finish_reason } #: Hash[Symbol, untyped]
    hash[:raw_finish_reason] = @raw_finish_reason if @raw_finish_reason
    hash[:model] = @model if @model
    hash
  end
end
