# frozen_string_literal: true
# rbs_inline: enabled

module Riffer::Providers::OpenAICompatible::Base64ImagesOnly
  # @rbs file: Riffer::Messages::User::FilePart
  # @rbs return: Symbol
  def file_delivery(file)
    file.image? ? :base64 : :unsupported
  end
end
