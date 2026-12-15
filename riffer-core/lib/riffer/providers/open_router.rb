# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::OpenRouter < Riffer::Providers::OpenAICompatible::ChatCompletionsAPI
  BASE_URL = "https://openrouter.ai/api/v1" #: String

  REASONING_TYPES = {
    "reasoning.text" => :text,
    "reasoning.summary" => :summary,
    "reasoning.encrypted" => :encrypted,
  }.freeze #: Hash[String, Symbol]

  # The +reasoning_details+ formats OpenRouter documents. Only parts tagged with
  # one of them are replayed, so parts from other adapters, or with no format,
  # never reach the request.
  REASONING_FORMATS = %w[
    unknown
    openai-responses-v1
    azure-openai-responses-v1
    bedrock-openai-responses-v1
    bedrock-xai-responses-v1
    xai-responses-v1
    meta-responses-v1
    anthropic-claude-v1
    google-gemini-v1
  ].freeze #: Array[String]

  #--
  #: () -> String
  def self.semconv_provider_name
    "openrouter"
  end

  private

  #--
  #: () -> untyped
  def client
    # A configured client is unchecked until here: it can still be the openai gem's, or a proxy or fake shaped like
    # it, so match the gem's interface rather than its class.
    resolved = super #: untyped
    return resolved unless resolved.respond_to?(:chat)

    if http_client?
      raise Riffer::ArgumentError,
            "With config.future.openrouter_http_client on, #{self.class} takes a Riffer::Providers::OpenAI::Client, " \
            "not the openai gem's OpenAI::Client; pass timeouts, retries and proxies through its connection: (see " \
            "the provider docs)"
    end

    Riffer::Deprecation.warn(
      id: :openrouter_gem_client,
      message: "#{self.class} on the openai gem's OpenAI::Client is deprecated and will be removed; set " \
               "config.future.openrouter_http_client = true or pass a Riffer::Providers::OpenAI::Client (see " \
               "UPGRADING.md).",
    )
    GemTransport.new(resolved)
  end

  #--
  #: () -> bool
  def http_client?
    Riffer.config.future.enabled?(:openrouter_http_client)
  end

  #--
  #: () -> untyped
  def global_client
    Riffer.config.openrouter.client
  end

  #--
  #: () -> untyped
  def build_client
    http_client? ? build_http_client : build_gem_client
  end

  #--
  #: () -> Riffer::Providers::OpenAI::Client
  def build_http_client
    key = api_key
    unless key
      raise Riffer::ArgumentError,
            "OpenRouter requires an API key: set config.openrouter.api_key or OPENROUTER_API_KEY"
    end

    Riffer::Providers::OpenAI::Client.new(api_key: key, base_url: BASE_URL, label: "OpenRouter")
  end

  #--
  #: () -> untyped
  def build_gem_client
    depends_on "openai"
    # Pass a nil api_key rather than omitting it: an omitted key lets the SDK
    # fall back to OPENAI_API_KEY and send an OpenAI credential to OpenRouter.
    ::OpenAI::Client.new(api_key: api_key, base_url: BASE_URL)
  end

  #--
  #: () -> String?
  def api_key
    Riffer.config.openrouter.api_key || ENV.fetch("OPENROUTER_API_KEY", nil)
  end

  #--
  #: (untyped) -> Hash[Symbol, untyped]
  def reasoning_params(reasoning)
    { reasoning: reasoning.is_a?(String) ? { effort: reasoning } : reasoning }
  end

  # OpenRouter exposes the legacy Chat Completions user field rather than
  # safety_identifier.
  #--
  #: (String) -> Hash[Symbol, untyped]
  def user_id_params(user_id)
    { user: user_id }
  end

  #--
  #: (Hash[Symbol, untyped]) -> Hash[Symbol, untyped]
  def execute_generate(params)
    response = super
    error = response[:error] #: Hash[Symbol, untyped]?
    return response unless error

    raise Riffer::APIError.new("OpenRouter API error (#{error[:code]}): #{error[:message]}", body: response.to_json)
  end

  #--
  #: (Hash[Symbol, untyped]) -> String?
  def native_finish_reason(choice)
    choice[:native_finish_reason]
  end

  #--
  #: (Hash[Symbol, untyped]) -> Array[Riffer::Messages::Assistant::ReasoningPart]
  def extract_reasoning(response)
    details = response.dig(:choices, 0, :message, :reasoning_details) || [] #: Array[Hash[Symbol, untyped]]
    details.filter_map { |detail| build_reasoning_part(detail) }
  end

  #--
  #: (Hash[Symbol, untyped], Hash[untyped, untyped]) -> Array[String]
  def accumulate_reasoning_delta(delta, accumulated)
    details = delta[:reasoning_details] || [] #: Array[Hash[Symbol, untyped]]
    details.each { |detail| accumulate_reasoning_detail(accumulated, detail) }
    details.filter_map { |detail| detail[:text] || detail[:summary] }.reject(&:empty?)
  end

  #--
  #: (Hash[untyped, untyped]) -> Array[Riffer::Messages::Assistant::ReasoningPart]
  def streamed_reasoning(accumulated)
    accumulated.values.filter_map { |detail| build_reasoning_part(detail) }
  end

  #--
  #: (Array[Riffer::Messages::Assistant::ReasoningPart]) -> Hash[Symbol, untyped]
  def reasoning_replay_params(reasoning)
    details = reasoning.filter_map do |part|
      convert_reasoning_part_to_detail(part) if REASONING_FORMATS.include?(part.format)
    end
    details.empty? ? {} : { reasoning_details: details }
  end

  #--
  #: (Hash[Symbol, untyped]) -> Riffer::Messages::Assistant::ReasoningPart?
  def build_reasoning_part(detail)
    type = REASONING_TYPES.fetch(detail[:type], nil)
    return nil unless type

    Riffer::Messages::Assistant::ReasoningPart.new(
      type: type,
      text: detail[:text] || detail[:summary],
      data: detail[:data],
      signature: detail[:signature],
      id: detail[:id],
      format: detail[:format],
    )
  end

  # OpenRouter streams one reasoning block as many fragments sharing an
  # +index+: prose and payload arrive in pieces to concatenate, while the
  # signature, id, and format arrive once, often on the last fragment. Keying
  # on +type+ as well keeps index-less fragments of different kinds apart.
  #--
  #: (Hash[untyped, untyped], Hash[Symbol, untyped]) -> void
  def accumulate_reasoning_detail(accumulated, detail)
    entry = accumulated[[detail[:index], detail[:type]]] ||= { type: detail[:type] }
    %i[text summary data].each { |key| (entry[key] ||= +"") << detail[key] if detail[key] }
    %i[signature id format].each { |key| entry[key] = detail[key] if detail[key] }
  end

  #--
  #: (Riffer::Messages::Assistant::ReasoningPart) -> Hash[Symbol, untyped]
  def convert_reasoning_part_to_detail(part)
    {
      type: REASONING_TYPES.key(part.type),
      (part.type == :summary ? :summary : :text) => part.text,
      data: part.data,
      signature: part.signature,
      id: part.id,
      format: part.format,
    }.compact
  end
end
