# frozen_string_literal: true
# rbs_inline: enabled

# @rbs module-self Riffer::Providers::Base
module Riffer::Providers::CompatibleVendor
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

  # Both the model prefix and the name of the vendor's config section.
  #
  # @rbs return: Symbol
  def vendor_key
    raise NotImplementedError, "Subclasses must implement #vendor_key"
  end

  # @rbs return: String
  def vendor_name
    raise NotImplementedError, "Subclasses must implement #vendor_name"
  end

  # @rbs return: String
  def default_base_url
    raise NotImplementedError, "Subclasses must implement #default_base_url"
  end

  # @rbs return: String
  def api_key_env
    "#{vendor_key.upcase}_API_KEY"
  end

  # @rbs return: Riffer::Config::CompatibleVendor
  def config_section
    Riffer.config.public_send(vendor_key)
  end

  # @rbs return: Riffer::Providers::OpenAI::Client | Riffer::Providers::Anthropic::Client
  def build_client
    api_key = resolve_setting(:api_key, env: api_key_env)
    unless api_key
      raise Riffer::ArgumentError,
            "#{vendor_name} requires an API key: pass api_key:, or set config.#{vendor_key}.api_key or #{api_key_env}"
    end

    base_url = resolve_setting(:base_url) || default_base_url
    client_class.new(api_key: api_key, base_url: base_url, label: vendor_name)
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
    "#{vendor_key}-v1"
  end
end
