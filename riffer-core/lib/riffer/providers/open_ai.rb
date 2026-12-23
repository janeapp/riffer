# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::OpenAI < Riffer::Providers::OpenAICompatible::ResponsesAPI
  WEB_SEARCH_TOOL_TYPE = "web_search_preview" #: String

  #--
  # @rbs return: String
  def self.semconv_provider_name
    "openai"
  end

  #--
  # @rbs api_key: String?
  # @rbs base_url: String?
  # @rbs organization: String?
  # @rbs project: String?
  # @rbs client: untyped
  # @rbs catalog: Riffer::Catalog?
  # @rbs return: void
  def initialize(api_key: nil, base_url: nil, organization: nil, project: nil, client: nil, catalog: nil)
    super(client: client, catalog: catalog)
    @constructor_settings = string_settings(
      api_key: api_key,
      base_url: base_url,
      organization: organization,
      project: project,
    )
  end

  private

  #--
  # @rbs return: untyped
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
  # @rbs return: Riffer::Config::OpenAI
  def config_section
    Riffer.config.openai
  end

  #--
  # @rbs return: Riffer::Providers::OpenAI::Client
  def build_client
    api_key = resolve_setting(:api_key, env: "OPENAI_API_KEY")
    unless api_key
      raise Riffer::ArgumentError,
            "OpenAI requires an API key: pass api_key:, or set config.openai.api_key or OPENAI_API_KEY"
    end

    base_url = resolve_setting(:base_url, env: "OPENAI_BASE_URL") || Client::DEFAULT_BASE_URL
    Client.new(api_key: api_key, base_url: base_url, headers: account_headers)
  end

  # A key with access to several organizations or projects bills its default one unless these name another.
  #--
  # @rbs return: Hash[String, String]
  def account_headers
    {
      "openai-organization" => resolve_setting(:organization, env: "OPENAI_ORG_ID"),
      "openai-project" => resolve_setting(:project, env: "OPENAI_PROJECT_ID"),
    }.compact
  end

  # Distinct from OpenRouter's +openai-responses-v1+: reasoning relayed through OpenRouter is
  # encrypted and stored under OpenRouter's organization, so neither side can replay the other's.
  #--
  # @rbs return: String
  def reasoning_format
    "openai-v1"
  end

  #--
  # @rbs return: bool
  def native_deferred_tools?
    true
  end

  #--
  # @rbs user_id: String
  # @rbs return: Hash[Symbol, untyped]
  def user_id_params(user_id)
    { safety_identifier: user_id }
  end

  #--
  # @rbs web_search: untyped
  # @rbs return: Hash[Symbol, untyped]
  def web_search_tool(web_search)
    { type: WEB_SEARCH_TOOL_TYPE, **(web_search.is_a?(Hash) ? web_search : {}) }
  end
end
