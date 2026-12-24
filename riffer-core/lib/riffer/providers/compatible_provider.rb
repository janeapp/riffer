# frozen_string_literal: true
# rbs_inline: enabled

# @rbs module-self Riffer::Providers::Base
module Riffer::Providers::CompatibleProvider
  # @rbs @constructor_settings: Hash[Symbol, untyped]?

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

  # Both the model prefix and the name of the provider's config section. A custom provider has no section, so it has
  # no key.
  #
  # @rbs return: Symbol?
  def provider_key
    nil
  end

  # @rbs return: String
  def label
    raise NotImplementedError, "Subclasses must implement #label, or their own #build_client"
  end

  # @rbs return: String
  def default_base_url
    raise NotImplementedError, "Subclasses must implement #default_base_url, or their own #build_client"
  end

  # @rbs return: String?
  def api_key_env
    key = provider_key
    "#{key.upcase}_API_KEY" if key
  end

  # @rbs return: untyped
  def config_section
    key = provider_key
    Riffer.config.public_send(key) if key
  end

  # @rbs return: Riffer::Providers::OpenAI::Client | Riffer::Providers::Anthropic::Client
  def build_client
    api_key = resolve_setting(:api_key, env: api_key_env)
    raise Riffer::ArgumentError, "#{label} requires an API key: #{api_key_sources.join(', or ')}" unless api_key

    base_url = resolve_setting(:base_url) || default_base_url
    client_class.new(api_key: api_key, base_url: base_url, label: label)
  end

  # @rbs return: Array[String]
  def api_key_sources
    [
      "pass api_key:",
      ("set config.#{provider_key}.api_key" if provider_key),
      ("set #{api_key_env}" if api_key_env),
    ].compact
  end
end
