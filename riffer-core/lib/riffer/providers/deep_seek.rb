# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::DeepSeek < Riffer::Providers::OpenAICompatible::ResponsesAPI
  include Riffer::Providers::OpenAICompatible::ImagesOnly

  # @rbs return: String
  def self.semconv_provider_name
    "deepseek"
  end

  private

  # @rbs return: Symbol
  def config_key
    :deepseek
  end

  # @rbs return: String
  def label
    "DeepSeek"
  end

  # @rbs return: String
  def default_base_url
    "https://api.deepseek.com"
  end

  # @rbs return: Array[Symbol]
  def unsupported_options
    %i[metadata]
  end

  # @rbs params: Hash[Symbol, untyped]
  # @rbs stream: bool
  # @rbs return: Hash[Symbol, untyped]
  def request_body(params, stream:)
    body = super
    # deepseek-v4-pro reads the developer role as a user message.
    input = body[:input].map { |item| item[:role] == "developer" ? item.merge(role: "system") : item }
    body.merge(input: input)
  end
end
