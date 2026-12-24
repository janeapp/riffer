# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::Groq < Riffer::Providers::OpenAICompatible::ChatCompletionsAPI
  include Riffer::Providers::OpenAICompatible::ImagesOnly

  private

  # @rbs return: Symbol
  def config_key
    :groq
  end

  # @rbs return: String
  def label
    "Groq"
  end

  # @rbs return: String
  def default_base_url
    "https://api.groq.com/openai/v1"
  end

  # @rbs return: Array[Symbol]
  def unsupported_options
    %i[metadata]
  end
end
