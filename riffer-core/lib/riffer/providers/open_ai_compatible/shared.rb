# frozen_string_literal: true
# rbs_inline: enabled

# @rbs module-self Riffer::Providers::Base
module Riffer::Providers::OpenAICompatible::Shared
  # @rbs file: Riffer::Messages::User::FilePart
  # @rbs return: Symbol
  def file_delivery(file)
    file.image? ? :url : :base64
  end

  private

  # @rbs (String _user_id) -> Hash[Symbol, untyped]
  def user_id_params(_user_id)
    {}
  end

  # @rbs return: singleton(Riffer::Providers::OpenAI::Client)
  def client_class
    Riffer::Providers::OpenAI::Client
  end

  # @rbs params: Hash[Symbol, untyped]
  # @rbs stream: bool
  # @rbs return: Hash[Symbol, untyped]
  def request_body(params, stream:)
    stream ? params.merge(stream: true) : params
  end

  # @rbs params: Hash[Symbol, untyped]
  # @rbs tags: Hash[String, untyped]
  # @rbs return: void
  def apply_tags!(params, tags)
    return if tags.empty?

    params[:metadata] = (params[:metadata] || {}).merge(tags) if supports_option?(:metadata)
    user_id = tags["user_id"]
    params.merge!(user_id_params(user_id)) if user_id
  end

  # @rbs response: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Riffer::Providers::TokenUsage?
  def extract_token_usage(response, request:)
    usage = response[:usage]
    return nil unless usage

    build_token_usage(usage, request)
  end

  # @rbs response: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: String?
  def extract_model(response, request:)
    response[:model]
  end

  # @rbs level: Symbol
  # @rbs return: Hash[Symbol, untyped]
  def default_reasoning_options(level)
    { reasoning: level == :off ? "none" : level.to_s }
  end

  # @rbs file: Riffer::Messages::User::FilePart
  # @rbs return: String | Riffer::HTTP::DataURI
  def data_uri(file)
    uri = Riffer::HTTP::DataURI.new(media_type: file.media_type, data: file.data.to_s)
    Riffer.config.stream_request_bodies ? uri : uri.to_s
  end

  # The API rejects file data without a filename.
  #
  # @rbs file: Riffer::Messages::User::FilePart
  # @rbs return: String
  def document_filename(file)
    file.filename || "file#{file.extension}"
  end
end
