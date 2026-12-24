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

  # Both the model prefix and the name of the provider's config section.
  #
  # @rbs return: Symbol
  def provider_key
    raise NotImplementedError, "Subclasses must implement #provider_key"
  end

  # @rbs return: String
  def label
    raise NotImplementedError, "Subclasses must implement #label"
  end

  # @rbs return: String
  def default_base_url
    raise NotImplementedError, "Subclasses must implement #default_base_url"
  end

  # @rbs return: String
  def api_key_env
    "#{provider_key.upcase}_API_KEY"
  end

  # @rbs return: Riffer::Config::CompatibleProvider
  def config_section
    Riffer.config.public_send(provider_key)
  end

  # @rbs return: Riffer::Providers::OpenAI::Client | Riffer::Providers::Anthropic::Client
  def build_client
    api_key = resolve_setting(:api_key, env: api_key_env)
    unless api_key
      raise Riffer::ArgumentError,
            "#{label} requires an API key: pass api_key:, or set config.#{provider_key}.api_key or #{api_key_env}"
    end

    base_url = resolve_setting(:base_url) || default_base_url
    client_class.new(api_key: api_key, base_url: base_url, label: label)
  end

  # @rbs return: singleton(Riffer::Providers::OpenAI::Client) | singleton(Riffer::Providers::Anthropic::Client)
  def client_class
    if is_a?(Riffer::Providers::AnthropicCompatible::MessagesAPI)
      Riffer::Providers::Anthropic::Client
    else
      Riffer::Providers::OpenAI::Client
    end
  end

  # @rbs return: String
  def reasoning_format
    "#{provider_key}-v1"
  end
end
