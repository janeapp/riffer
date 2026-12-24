# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::Nebius < Riffer::Providers::OpenAICompatible::ChatCompletionsAPI
  include Riffer::Providers::OpenAICompatible::ImagesOnly

  private

  # @rbs return: Symbol
  def config_key
    :nebius
  end

  # @rbs return: String
  def label
    "Nebius"
  end

  # @rbs return: String
  def default_base_url
    "https://api.tokenfactory.nebius.com/v1"
  end

  # @rbs return: Array[Symbol]
  def unsupported_options
    %i[metadata]
  end

  # @rbs return: String
  def reasoning_format
    "nebius-v1"
  end
end
