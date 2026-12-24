# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::Vercel < Riffer::Providers::OpenAICompatible::ChatCompletionsAPI
  private

  # @rbs return: Symbol
  def config_key
    :vercel
  end

  # @rbs return: String
  def label
    "Vercel AI Gateway"
  end

  # @rbs return: String
  def default_base_url
    "https://ai-gateway.vercel.sh/v1"
  end

  # @rbs return: String
  def api_key_env
    "AI_GATEWAY_API_KEY"
  end

  # @rbs return: Array[Symbol]
  def unsupported_options
    %i[metadata]
  end
end
