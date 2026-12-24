# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::XAI < Riffer::Providers::OpenAICompatible::ResponsesAPI
  include Riffer::Providers::OpenAICompatible::ImagesOnly

  # @rbs return: String
  def self.semconv_provider_name
    "x_ai"
  end

  private

  # @rbs return: Symbol
  def config_key
    :xai
  end

  # @rbs return: String
  def label
    "xAI"
  end

  # @rbs return: String
  def default_base_url
    "https://api.grok.com/v1"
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
    # xAI's docs only show the system role.
    input = body[:input].map { |item| item[:role] == "developer" ? item.merge(role: "system") : item }
    body.merge(input: input)
  end
end
