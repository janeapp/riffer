# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::OpenRouter::Client < Riffer::Providers::OpenAI::Client
  #--
  #: (api_key: String, ?base_url: String, ?headers: Hash[String, String], ?connection: Faraday::Connection?) -> void
  def initialize(api_key:, base_url: Riffer::Providers::OpenRouter::BASE_URL, headers: {}, connection: nil)
    super
  end

  private

  #--
  #: () -> String
  def error_label
    "OpenRouter"
  end
end
