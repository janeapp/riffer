# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::DeepInfra < Riffer::Providers::OpenAICompatible::ResponsesAPI
  include Riffer::Providers::OpenAICompatible::ImagesOnly

  # @rbs return: String
  def self.semconv_provider_name
    "deepinfra"
  end

  private

  # @rbs return: Symbol
  def config_key
    :deepinfra
  end

  # @rbs return: String
  def label
    "DeepInfra"
  end

  # @rbs return: String
  def default_base_url
    "https://api.deepinfra.com/v1"
  end
end
