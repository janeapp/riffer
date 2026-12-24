# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::HuggingFace < Riffer::Providers::OpenAICompatible::ChatCompletionsAPI
  include Riffer::Providers::OpenAICompatible::ImagesOnly

  private

  # @rbs return: Symbol
  def config_key
    :hugging_face
  end

  # @rbs return: String
  def label
    "Hugging Face"
  end

  # @rbs return: String
  def default_base_url
    "https://router.huggingface.co/v1"
  end

  # @rbs return: String
  def api_key_env
    "HF_TOKEN"
  end

  # @rbs return: Array[Symbol]
  def unsupported_options
    %i[metadata]
  end
end
