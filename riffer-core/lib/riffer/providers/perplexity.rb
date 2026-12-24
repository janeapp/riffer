# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::Perplexity < Riffer::Providers::OpenAICompatible::ChatCompletionsAPI
  private

  # @rbs return: Symbol
  def config_key
    :perplexity
  end

  # @rbs return: String
  def label
    "Perplexity"
  end

  # @rbs return: String
  def default_base_url
    "https://api.perplexity.ai/orchestrator/v1"
  end

  # @rbs return: Array[Symbol]
  def unsupported_options
    %i[metadata]
  end

  # @rbs return: String
  def reasoning_format
    "perplexity-v1"
  end
end
