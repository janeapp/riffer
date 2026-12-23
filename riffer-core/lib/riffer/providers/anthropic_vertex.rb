# frozen_string_literal: true
# rbs_inline: enabled

# Claude models on Gemini Enterprise Agent Platform (formerly Vertex AI), through
# its rawPredict endpoints. Shares config.google_cloud and GoogleCloud::Client
# with the google_cloud provider.
class Riffer::Providers::AnthropicVertex < Riffer::Providers::AnthropicCompatible::MessagesAPI
  include Riffer::Providers::GoogleCloud::Settings

  # Matches the Anthropic provider. Agent Platform also accepts "vertex-2023-10-16".
  DEFAULT_ANTHROPIC_VERSION = "2026-10-21" #: String

  # Agent Platform model ids may carry an +@version+ suffix.
  VALID_MODEL_PATTERN = /\A[a-zA-Z0-9._@-]+\z/ #: Regexp

  #--
  # @rbs return: String
  def self.semconv_provider_name
    "gcp.vertex_ai"
  end

  # Agent Platform rejects URL sources, so riffer downloads the file and sends it inline.
  #--
  # @rbs file: Riffer::Messages::User::FilePart
  # @rbs return: Symbol
  def file_delivery(file)
    file.text? ? :bytes : :base64
  end

  private

  # Agent Platform takes the API version in the body, in place of the
  # anthropic-version header. Override in a subclass to send another version.
  #--
  # @rbs return: String
  def anthropic_version
    DEFAULT_ANTHROPIC_VERSION
  end

  # The model goes in the URL rather than the body.
  #--
  # @rbs model: String?
  # @rbs stream: bool
  # @rbs return: String
  def messages_path(model, stream:)
    validate_model!(model)
    "publishers/anthropic/models/#{model}:#{stream ? 'streamRawPredict' : 'rawPredict'}"
  end

  #--
  # @rbs params: Hash[Symbol, untyped]
  # @rbs stream: bool
  # @rbs return: Hash[Symbol, untyped]
  def request_body(params, stream:)
    body = { anthropic_version: anthropic_version, **params.except(:model) }
    stream ? body.merge(stream: true) : body
  end

  #--
  # @rbs model: String?
  # @rbs return: void
  def validate_model!(model)
    return if model.is_a?(String) && model.match?(VALID_MODEL_PATTERN)

    raise Riffer::ArgumentError,
          "Invalid model name: #{model.inspect}. Model must contain only alphanumeric characters, " \
          "hyphens, dots, underscores, and @."
  end
end
