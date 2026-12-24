# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::Together < Riffer::Providers::OpenAICompatible::ChatCompletionsAPI
  include Riffer::Providers::OpenAICompatible::ImagesOnly

  private

  # @rbs return: Symbol
  def config_key
    :together
  end

  # @rbs return: String
  def label
    "Together AI"
  end

  # @rbs return: String
  def default_base_url
    "https://api.together.ai/v1"
  end

  # @rbs return: Array[Symbol]
  def unsupported_options
    %i[metadata]
  end

  # @rbs return: String
  def reasoning_format
    "together-v1"
  end

  # @rbs reasoning: untyped
  # @rbs return: Hash[Symbol, untyped]
  def reasoning_params(reasoning)
    reasoning == "none" ? { reasoning: { enabled: false } } : super
  end

  # @rbs usage: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Riffer::Providers::TokenUsage
  def build_token_usage(usage, request)
    # Some models report cached_tokens beside the other counts instead of in prompt_tokens_details.
    super({ prompt_tokens_details: usage.slice(:cached_tokens), **usage }, request)
  end
end
