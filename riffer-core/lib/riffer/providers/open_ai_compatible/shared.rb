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
