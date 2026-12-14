# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::AzureOpenAI::Client < Riffer::Providers::OpenAI::Client
  # An Azure resource has no default endpoint, so +base_url+ is required.
  #--
  #: (api_key: String, base_url: String, ?headers: Hash[String, String], ?connection: Faraday::Connection?) -> void
  def initialize(api_key:, base_url:, headers: {}, connection: nil)
    super
  end

  private

  #--
  #: () -> String
  def error_label
    "Azure OpenAI"
  end
end
