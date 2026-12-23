# frozen_string_literal: true
# rbs_inline: enabled

# No ordering guarantee relative to the other done events.
class Riffer::StreamEvents::ProviderMetadataDone < Riffer::StreamEvents::Base
  attr_reader :provider_metadata #: Hash[String, String] # @dynamic provider_metadata

  #--
  # @rbs provider_metadata: Hash[String, String]
  # @rbs role: Symbol
  # @rbs return: void
  def initialize(provider_metadata:, role: :assistant)
    unless provider_metadata.is_a?(Hash) && provider_metadata.all? { |pair| pair.all?(String) }
      raise Riffer::ArgumentError, "provider_metadata must map Strings to Strings, got #{provider_metadata.inspect}"
    end

    super(role: role)
    @provider_metadata = provider_metadata.to_h { |key, value| [key, value.dup.freeze] }.freeze
  end

  #--
  # @rbs return: Hash[Symbol, untyped]
  def to_h
    { role: @role, provider_metadata: @provider_metadata }
  end
end
