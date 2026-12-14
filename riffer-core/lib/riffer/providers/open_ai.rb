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
  def global_client
    Riffer.config.openai.client
  end

  #--
  #: () -> untyped
  def build_client
    # The SDK falls back to +OPENAI_API_KEY+ / +OPENAI_BASE_URL+ only for a missing argument; an
    # explicit nil suppresses that fallback.
    ::OpenAI::Client.new(**{
      api_key: Riffer.config.openai.api_key,
      base_url: Riffer.config.openai.base_url,
    }.compact)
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
    tool = { type: WEB_SEARCH_TOOL_TYPE } #: Hash[Symbol, untyped]
    tool.merge!(web_search) if web_search.is_a?(Hash)
    tool
  end
end
