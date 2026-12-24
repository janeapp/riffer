# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::Cerebras < Riffer::Providers::OpenAICompatible::ChatCompletionsAPI
  include Riffer::Providers::OpenAICompatible::Base64ImagesOnly

  private

  # @rbs return: Symbol
  def config_key
    :cerebras
  end

  # @rbs return: String
  def label
    "Cerebras"
  end

  # @rbs return: String
  def default_base_url
    "https://api.cerebras.ai/v1"
  end

  # @rbs return: Array[Symbol]
  def unsupported_options
    %i[metadata]
  end

  # @rbs return: String
  def reasoning_format
    "cerebras-v1"
  end
end
