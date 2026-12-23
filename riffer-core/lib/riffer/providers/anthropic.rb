# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::Anthropic < Riffer::Providers::AnthropicCompatible::MessagesAPI
  #--
  # @rbs return: String
  def self.semconv_provider_name
    "anthropic"
  end

  #--
  # @rbs api_key: String?
  # @rbs base_url: String?
  # @rbs client: untyped
  # @rbs catalog: Riffer::Catalog?
  # @rbs return: void
  def initialize(api_key: nil, base_url: nil, client: nil, catalog: nil)
    super(client: client, catalog: catalog)
    @constructor_settings = string_settings(api_key: api_key, base_url: base_url)
  end

  private

  #--
  # @rbs return: untyped
  def client
    resolved = super
    if defined?(::Anthropic::Client) && resolved.is_a?(::Anthropic::Client) # steep:ignore UnknownConstant
      raise Riffer::ArgumentError,
            "client: and config.anthropic.client take a Riffer::Providers::Anthropic::Client; pass timeouts, " \
            "retries and proxies through its connection: (see the Anthropic provider docs)"
    end

    resolved
  end

  #--
  # @rbs return: Riffer::Config::Anthropic
  def config_section
    Riffer.config.anthropic
  end

  #--
  # @rbs return: Riffer::Providers::Anthropic::Client
  def build_client
    api_key = resolve_setting(:api_key, env: "ANTHROPIC_API_KEY")
    unless api_key
      raise Riffer::ArgumentError,
            "Anthropic requires an API key: pass api_key:, or set config.anthropic.api_key or ANTHROPIC_API_KEY"
    end

    base_url = resolve_setting(:base_url, env: "ANTHROPIC_BASE_URL") || Client::DEFAULT_BASE_URL
    Client.new(api_key: api_key, base_url: base_url)
  end
end
