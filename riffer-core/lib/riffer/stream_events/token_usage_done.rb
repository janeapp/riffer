# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::StreamEvents::TokenUsageDone < Riffer::StreamEvents::Base
  attr_reader :token_usage #: Riffer::Providers::TokenUsage # @dynamic token_usage

  #--
  # @rbs token_usage: Riffer::Providers::TokenUsage
  # @rbs role: Symbol
  # @rbs return: void
  def initialize(token_usage:, role: :assistant)
    super(role: role)
    @token_usage = token_usage
  end

  #--
  # @rbs return: Hash[Symbol, untyped]
  def to_h
    { role: @role, token_usage: @token_usage.to_h }
  end
end
