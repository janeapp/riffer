# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::Mistral < Riffer::Providers::OpenAICompatible::ResponsesAPI
  # @rbs return: String
  def self.semconv_provider_name
    "mistral_ai"
  end

  private

  # @rbs return: Symbol
  def config_key
    :mistral
  end

  # @rbs return: String
  def label
    "Mistral"
  end

  # @rbs return: String
  def default_base_url
    "https://api.mistral.ai/v1"
  end
end
