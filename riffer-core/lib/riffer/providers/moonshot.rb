# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::Moonshot < Riffer::Providers::OpenAICompatible::ChatCompletionsAPI
  include Riffer::Providers::OpenAICompatible::Base64ImagesOnly

  # @rbs return: String
  def self.semconv_provider_name
    "moonshot_ai"
  end

  private

  # @rbs return: Symbol
  def config_key
    :moonshot
  end

  # @rbs return: String
  def label
    "Moonshot AI"
  end

  # @rbs return: String
  def default_base_url
    "https://api.moonshot.ai/v1"
  end

  # @rbs return: Array[Symbol]
  def unsupported_options
    %i[metadata]
  end

  # @rbs return: String
  def reasoning_format
    "moonshot-v1"
  end

  # @rbs params: Hash[Symbol, untyped]
  # @rbs stream: bool
  # @rbs return: Hash[Symbol, untyped]
  def request_body(params, stream:)
    body = super
    # Moonshot requires content on every message, including one that only calls tools.
    body.merge(messages: body[:messages].map { |message| { content: "", **message } })
  end
end
