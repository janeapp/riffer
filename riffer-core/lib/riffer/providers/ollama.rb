# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::Ollama < Riffer::Providers::OpenAICompatible::ChatCompletionsAPI
  include Riffer::Providers::OpenAICompatible::Base64ImagesOnly

  private

  # @rbs return: Symbol
  def config_key
    :ollama
  end

  # @rbs return: String
  def label
    "Ollama"
  end

  # @rbs return: String
  def default_base_url
    "https://ollama.com/v1"
  end

  # @rbs return: Array[Symbol]
  def unsupported_options
    %i[metadata structured_output]
  end
end
