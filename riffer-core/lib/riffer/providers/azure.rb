# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::Azure < Riffer::Providers::OpenAI
  #--
  # @rbs return: String
  def self.semconv_provider_name
    "azure.ai.openai"
  end

  #--
  # @rbs api_key: String?
  # @rbs endpoint: String?
  # @rbs client: untyped
  # @rbs catalog: Riffer::Catalog?
  # @rbs return: void
  def initialize(api_key: nil, endpoint: nil, client: nil, catalog: nil)
    super(client: client, catalog: catalog)
    @constructor_settings = string_settings(api_key: api_key, endpoint: endpoint)
  end

  private

  #--
  # @rbs return: Riffer::Config::Azure
  def config_section
    Riffer.config.azure
  end

  #--
  # @rbs return: Riffer::Providers::Azure::Client
  def build_client
    # Only Azure's own settings, never OPENAI_API_KEY or OPENAI_BASE_URL, so an OpenAI key is never sent to Azure.
    api_key = resolve_setting(:api_key, env: "AZURE_OPENAI_API_KEY")
    endpoint = resolve_setting(:endpoint, env: "AZURE_OPENAI_ENDPOINT")
    unless api_key && endpoint
      raise Riffer::ArgumentError,
            "Azure requires an API key and endpoint: pass api_key: and endpoint:, or set config.azure.api_key and " \
            "config.azure.endpoint, or AZURE_OPENAI_API_KEY and AZURE_OPENAI_ENDPOINT"
    end

    Client.new(api_key: api_key, base_url: endpoint)
  end

  # Azure resolves and decrypts reasoning items only within the resource that produced them.
  #--
  # @rbs return: String
  def reasoning_format
    "azure-openai-v1"
  end
end
