# frozen_string_literal: true
# rbs_inline: enabled

# No ordering guarantee relative to the other done events.
class Riffer::StreamEvents::ProviderMetadataDone < Riffer::StreamEvents::Base
  attr_reader :provider_metadata #: Hash[String, String] # @dynamic provider_metadata

  # @rbs provider_metadata: Hash[String, String]
  # @rbs role: Symbol
  # @rbs return: void
  def initialize(provider_metadata:, role: :assistant)
    Riffer::Helpers::Validate.string_hash(provider_metadata, attribute: "provider_metadata")

    super(role: role)
    @provider_metadata = provider_metadata.to_h { |key, value| [key, value.dup.freeze] }.freeze
  end

  # @rbs return: Hash[Symbol, untyped]
  def to_h
    { role: @role, provider_metadata: @provider_metadata }
  end
end
