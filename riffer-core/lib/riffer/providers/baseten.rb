# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::Baseten < Riffer::Providers::OpenAICompatible::ChatCompletionsAPI
  include Riffer::Providers::OpenAICompatible::ImagesOnly

  private

  # @rbs return: Symbol
  def config_key
    :baseten
  end

  # @rbs return: String
  def label
    "Baseten"
  end

  # @rbs return: String
  def default_base_url
    "https://inference.baseten.co/v1"
  end

  # @rbs return: Array[Symbol]
  def unsupported_options
    %i[metadata]
  end

  # @rbs return: String
  def reasoning_format
    "baseten-v1"
  end

  # @rbs params: Hash[Symbol, untyped]
  # @rbs stream: bool
  # @rbs return: Hash[Symbol, untyped]
  def request_body(params, stream:)
    body = super
    return body unless stream

    # Baseten otherwise reports the usage so far in every chunk, and each report would count as the total.
    body.merge(stream_options: { continuous_usage_stats: false, **body[:stream_options] })
  end
end
