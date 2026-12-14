# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::OpenAI::Client < Riffer::HTTP::Client
  # @rbs @api_key: String
  # @rbs @base_url: String

  DEFAULT_BASE_URL = "https://api.openai.com/v1" #: String

  #--
  #: (api_key: String, ?base_url: String, ?headers: Hash[String, String], ?connection: Faraday::Connection?) -> void
  def initialize(api_key:, base_url: DEFAULT_BASE_URL, headers: {}, connection: nil)
    super(headers: headers, connection: connection)
    @api_key = api_key
    @base_url = base_url.chomp("/")
  end

  private

  #--
  #: (String) -> String
  def url_for(path)
    "#{@base_url}/#{path}"
  end

  #--
  #: () -> Hash[String, String]
  def headers
    { "authorization" => "Bearer #{@api_key}" }
  end

  #--
  #: () -> String
  def error_label
    "OpenAI"
  end
end
