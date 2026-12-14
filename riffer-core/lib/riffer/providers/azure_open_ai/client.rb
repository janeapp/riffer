# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::AzureOpenAI::Client < Riffer::Providers::OpenAI::Client
  # An Azure resource has no default endpoint, so +base_url+ is required.
  #--
  #: (api_key: String, base_url: String, ?headers: Hash[String, String], ?connection: Faraday::Connection?) -> void
  def initialize(api_key:, base_url:, headers: {}, connection: nil)
    super(api_key: api_key, base_url: base_url, label: "Azure OpenAI", headers: headers, connection: connection)
  end
end
