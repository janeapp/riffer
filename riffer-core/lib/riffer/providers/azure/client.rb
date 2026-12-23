# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::Azure::Client < Riffer::Providers::OpenAI::Client
  # An Azure resource has no default endpoint, so +base_url+ is required.
  #--
  # @rbs api_key: String
  # @rbs base_url: String
  # @rbs headers: Hash[String, String]
  # @rbs connection: Faraday::Connection?
  # @rbs return: void
  def initialize(api_key:, base_url:, headers: {}, connection: nil)
    super(api_key: api_key, base_url: base_url, label: "Azure", headers: headers, connection: connection)
  end
end
