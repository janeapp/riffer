# frozen_string_literal: true
# rbs_inline: enabled

require "zeitwerk"

loader = Zeitwerk::Loader.for_gem
loader.inflector.inflect(
  "open_ai" => "OpenAI",
  "open_router" => "OpenRouter",
  "sse" => "SSE",
  "http" => "HTTP",
  "json_body" => "JSONBody",
  "data_uri" => "DataURI",
  "messages_api" => "MessagesAPI",
  "open_ai_compatible" => "OpenAICompatible",
  "responses_api" => "ResponsesAPI",
  "chat_completions_api" => "ChatCompletionsAPI",
)
# Test-framework wiring a consumer requires by hand; neither file defines the
# constant its path implies, and both reference framework constants riffer
# never loads itself.
loader.ignore(
  "#{__dir__}/riffer/testing/rspec.rb",
  "#{__dir__}/riffer/testing/minitest.rb",
)
loader.setup

module Riffer
  extend self

  # @rbs @config: Riffer::Config?

  class Error < StandardError; end

  class ArgumentError < ::ArgumentError; end

  class InvalidToolsError < ArgumentError; end

  class ValidationError < Error; end

  class APIError < Error
    attr_reader :status #: Integer? # @dynamic status
    attr_reader :body #: String? # @dynamic body
    attr_reader :headers #: Hash[String, String] # @dynamic headers

    # @rbs message: String?
    # @rbs status: Integer?
    # @rbs body: String?
    # @rbs headers: Hash[String, String]
    # @rbs return: void
    def initialize(message = nil, status: nil, body: nil, headers: {})
      super(message)
      @status = status
      @body = body
      @headers = headers
    end
  end

  # Rescue it in the tool to clean up; otherwise it becomes a
  # +:timeout_error+ response.
  class TimeoutError < Error; end

  class ToolExecutionError < Error; end

  # Events already yielded were delivered; the request is safe to retry.
  class IncompleteStreamError < Error; end

  class FileError < Error; end

  class FileUnsupportedError < FileError; end

  class FileDownloadsDisabledError < FileError; end

  class FileDownloadError < FileError; end

  class FileEncodingError < FileError; end

  class FileDataMissingError < FileError; end

  class DuplicateIdentifierError < Error; end

  class DeprecationError < Error; end

  # @rbs return: Riffer::Config
  def config
    @config ||= Config.new
  end

  # Builds the catalog after the block, so a bad catalog file fails boot.
  #
  # @rbs &: ?(Riffer::Config) -> void
  # @rbs return: void
  def configure(&)
    yield config if block_given?
    config.reload_catalog
  end

  # @rbs return: String
  def version
    VERSION
  end
end
