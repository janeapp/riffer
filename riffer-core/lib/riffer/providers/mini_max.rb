# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::MiniMax < Riffer::Providers::OpenAICompatible::ChatCompletionsAPI
  include Riffer::Providers::OpenAICompatible::ImagesOnly

  # @rbs return: String
  def self.semconv_provider_name
    "minimax"
  end

  private

  # @rbs return: Symbol
  def config_key
    :minimax
  end

  # @rbs return: String
  def label
    "MiniMax"
  end

  # @rbs return: String
  def default_base_url
    "https://api.minimax.io/v1"
  end

  # @rbs return: Array[Symbol]
  def unsupported_options
    %i[metadata structured_output]
  end

  # @rbs return: String
  def reasoning_format
    "minimax-v1"
  end

  # @rbs params: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Hash[Symbol, untyped]
  def execute_generate(params, request:)
    super.tap { |response| raise_error_in_successful_response!(response) }
  end

  # @rbs chunk: Hash[Symbol, untyped]
  # @rbs state: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs request: Riffer::Providers::Request
  # @rbs return: void
  def handle_stream_chunk(chunk, state:, yielder:, request:)
    raise_error_in_successful_response!(chunk)
    super
  end

  # @rbs response: Hash[Symbol, untyped]
  # @rbs return: void
  def raise_error_in_successful_response!(response)
    code, message = (response[:base_resp] || {}).values_at(:status_code, :status_msg)
    return if code.nil? || code.zero?

    raise Riffer::APIError.new("#{label} API error (#{code}): #{message}", body: response.to_json)
  end
end
