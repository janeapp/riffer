# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::Fireworks < Riffer::Providers::OpenAICompatible::ChatCompletionsAPI
  include Riffer::Providers::OpenAICompatible::ImagesOnly

  private

  # @rbs return: Symbol
  def config_key
    :fireworks
  end

  # @rbs return: String
  def label
    "Fireworks AI"
  end

  # @rbs return: String
  def default_base_url
    "https://api.fireworks.ai/inference/v1"
  end

  # @rbs return: String
  def reasoning_format
    "fireworks-v1"
  end
end
