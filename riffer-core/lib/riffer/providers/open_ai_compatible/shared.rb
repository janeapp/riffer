# frozen_string_literal: true
# rbs_inline: enabled

module Riffer::Providers::OpenAICompatible::Shared
  #--
  #: (Riffer::Messages::User::FilePart) -> Symbol
  def file_delivery(file)
    file.image? ? :url : :base64
  end

  private

  # The reserved user_id tag always goes in metadata; this adds the vendor's own field for it.
  #--
  #: (String) -> Hash[Symbol, untyped]
  def user_id_params(_user_id)
    {}
  end

  #--
  #: (Hash[Symbol, untyped], stream: bool) -> Hash[Symbol, untyped]
  def request_body(params, stream:)
    stream ? params.merge(stream: true) : params
  end

  #--
  #: (Hash[Symbol, untyped], Hash[String, untyped]) -> void
  def apply_tags!(params, tags)
    return if tags.empty?

    params[:metadata] = (params[:metadata] || {}).merge(tags)
    user_id = tags["user_id"]
    params.merge!(user_id_params(user_id)) if user_id
  end

  #--
  #: (Hash[Symbol, untyped]) -> Riffer::Providers::TokenUsage?
  def extract_token_usage(response)
    usage = response[:usage]
    return nil unless usage

    build_token_usage(usage)
  end

  #--
  #: (Hash[Symbol, untyped]) -> String?
  def extract_model(response)
    response[:model]
  end

  #--
  #: (Symbol) -> Hash[Symbol, untyped]
  def default_reasoning_options(level)
    { reasoning: level == :off ? "none" : level.to_s }
  end

  # The API rejects file data without a filename.
  #--
  #: (Riffer::Messages::User::FilePart) -> String
  def document_filename(file)
    file.filename || "file#{file.extension}"
  end
end
