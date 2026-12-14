# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::AzureOpenAI < Riffer::Providers::OpenAI
  #--
  #: () -> String
  def self.semconv_provider_name
    "azure.ai.openai"
  end

  private

  #--
  #: () -> untyped
  def global_client
    Riffer.config.azure_openai.client
  end

  #--
  #: () -> Riffer::Providers::AzureOpenAI::Client
  def build_http_client
    api_key, endpoint = credentials
    unless api_key && endpoint
      raise Riffer::ArgumentError,
            "Azure OpenAI requires an API key and endpoint: set config.azure_openai.api_key and " \
            "config.azure_openai.endpoint, or AZURE_OPENAI_API_KEY and AZURE_OPENAI_ENDPOINT"
    end

    Client.new(api_key: api_key, base_url: endpoint)
  end

  #--
  #: () -> untyped
  def build_gem_client
    depends_on "openai"
    api_key, endpoint = credentials
    # Pass nils rather than omitting them: an omitted argument lets the gem fall back to OPENAI_API_KEY /
    # OPENAI_BASE_URL, sending an OpenAI credential to Azure or Azure's key elsewhere.
    ::OpenAI::Client.new(api_key: api_key, base_url: endpoint)
  end

  # Reads only Azure's own settings, never OPENAI_API_KEY or OPENAI_BASE_URL, so an OpenAI key is never sent to
  # Azure.
  #--
  #: () -> [String?, String?]
  def credentials
    config = Riffer.config.azure_openai
    [config.api_key || ENV.fetch("AZURE_OPENAI_API_KEY", nil),
     config.endpoint || ENV.fetch("AZURE_OPENAI_ENDPOINT", nil),]
  end

  # Azure resolves and decrypts reasoning items only within the resource that produced them.
  #--
  #: () -> String
  def reasoning_format
    "azure-openai-v1"
  end
end
