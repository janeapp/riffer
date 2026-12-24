# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::ZAI < Riffer::Providers::OpenAICompatible::ChatCompletionsAPI
  private

  # @rbs return: Symbol
  def config_key
    :zai
  end

  # @rbs return: String
  def label
    "Z.ai"
  end

  # @rbs return: String
  def default_base_url
    "https://api.z.ai/api/paas/v4"
  end

  # @rbs return: Array[Symbol]
  def unsupported_options
    %i[metadata stream_options structured_output]
  end

  # @rbs return: String
  def reasoning_format
    "zai-v1"
  end
end
