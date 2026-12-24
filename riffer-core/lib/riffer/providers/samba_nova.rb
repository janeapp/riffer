# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::SambaNova < Riffer::Providers::OpenAICompatible::ChatCompletionsAPI
  include Riffer::Providers::OpenAICompatible::Base64ImagesOnly

  # @rbs return: String
  def self.semconv_provider_name
    "sambanova"
  end

  private

  # @rbs return: Symbol
  def config_key
    :sambanova
  end

  # @rbs return: String
  def label
    "SambaNova"
  end

  # @rbs return: String
  def default_base_url
    "https://api.sambanova.ai/v1"
  end

  # @rbs return: Array[Symbol]
  def unsupported_options
    %i[metadata]
  end

  # @rbs reasoning: untyped
  # @rbs return: Hash[Symbol, untyped]
  def reasoning_params(reasoning)
    reasoning == "none" ? { chat_template_kwargs: { enable_thinking: false } } : super
  end
end
