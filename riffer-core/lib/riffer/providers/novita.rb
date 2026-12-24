# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::Novita < Riffer::Providers::OpenAICompatible::ChatCompletionsAPI
  include Riffer::Providers::OpenAICompatible::ImagesOnly

  private

  # @rbs return: Symbol
  def config_key
    :novita
  end

  # @rbs return: String
  def label
    "Novita AI"
  end

  # @rbs return: String
  def default_base_url
    "https://api.novita.ai/openai/v1"
  end

  # @rbs return: Array[Symbol]
  def unsupported_options
    %i[metadata]
  end

  # @rbs reasoning: untyped
  # @rbs return: Hash[Symbol, untyped]
  def reasoning_params(reasoning)
    reasoning == "none" ? { enable_thinking: false } : super
  end

  # @rbs params: Hash[Symbol, untyped]
  # @rbs stream: bool
  # @rbs return: Hash[Symbol, untyped]
  def request_body(params, stream:)
    # Without it, Novita puts a model's reasoning in its answer.
    { separate_reasoning: true, **super }
  end
end
