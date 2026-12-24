# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::Alibaba < Riffer::Providers::OpenAICompatible::ChatCompletionsAPI
  include Riffer::Providers::OpenAICompatible::ImagesOnly

  private

  # @rbs return: Symbol
  def config_key
    :alibaba
  end

  # @rbs return: String
  def label
    "Alibaba Cloud"
  end

  # @rbs return: String
  def default_base_url
    "https://dashscope-intl.aliyuncs.com/compatible-mode/v1"
  end

  # @rbs return: String
  def api_key_env
    "DASHSCOPE_API_KEY"
  end

  # @rbs return: Array[Symbol]
  def unsupported_options
    %i[metadata]
  end

  # @rbs return: String
  def reasoning_format
    "alibaba-v1"
  end
end
