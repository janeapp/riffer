# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::OpenAI < Riffer::Providers::OpenAICompatible::ResponsesAPI
  WEB_SEARCH_TOOL_TYPE = "web_search_preview" #: String

  #--
  #: () -> String
  def self.semconv_provider_name
    "openai"
  end

  private

  #--
  #: () -> untyped
  def client
    # A configured client is unchecked until here: it can still be the openai gem's, or a proxy or fake shaped like
    # it, so match the gem's interface rather than its class.
    resolved = super #: untyped
    return resolved unless resolved.respond_to?(:responses)

    raise Riffer::ArgumentError,
          "#{self.class} takes a #{self.class}::Client, not the openai gem's OpenAI::Client; pass timeouts, retries " \
          "and proxies through its connection: (see UPGRADING.md)"
  end

  #--
  #: () -> untyped
  def global_client
    Riffer.config.openai.client
  end

  #--
  #: () -> Riffer::Providers::OpenAI::Client
  def build_client
    config = Riffer.config.openai
    api_key = config.api_key || ENV.fetch("OPENAI_API_KEY", nil)
    unless api_key
      raise Riffer::ArgumentError,
            "OpenAI requires an API key: set config.openai.api_key or OPENAI_API_KEY"
    end

    base_url = config.base_url || ENV.fetch("OPENAI_BASE_URL", nil) || Client::DEFAULT_BASE_URL
    Client.new(api_key: api_key, base_url: base_url, headers: account_headers(config))
  end

  # A key with access to several organizations or projects bills its default one unless these name another.
  #--
  #: (Riffer::Config::OpenAI) -> Hash[String, String]
  def account_headers(config)
    {
      "openai-organization" => config.organization || ENV.fetch("OPENAI_ORG_ID", nil),
      "openai-project" => config.project || ENV.fetch("OPENAI_PROJECT_ID", nil),
    }.compact
  end

  # Distinct from OpenRouter's +openai-responses-v1+: reasoning relayed through OpenRouter is
  # encrypted and stored under OpenRouter's organization, so neither side can replay the other's.
  #--
  #: () -> String
  def reasoning_format
    "openai-v1"
  end

  #--
  #: () -> bool
  def native_deferred_tools?
    true
  end

  #--
  #: (String) -> Hash[Symbol, untyped]
  def user_id_params(user_id)
    { safety_identifier: user_id }
  end

  #--
  #: (untyped) -> Hash[Symbol, untyped]
  def web_search_tool(web_search)
    { type: WEB_SEARCH_TOOL_TYPE, **(web_search.is_a?(Hash) ? web_search : {}) }
  end
end
