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

  # @rbs return: String
  def self.semconv_provider_name
    "openrouter"
  end

  # @rbs api_key: String?
  # @rbs client: untyped
  # @rbs catalog: Riffer::Catalog?
  # @rbs return: void
  def initialize(api_key: nil, client: nil, catalog: nil)
    super(client: client, catalog: catalog)
    @constructor_settings = string_settings(api_key: api_key)
  end

  private

  # @rbs return: untyped
  def client
    # A configured client is unchecked until here: it can still be the openai gem's, or a proxy or fake shaped like
    # it, so match the gem's interface rather than its class.
    resolved = super #: untyped
    return resolved unless resolved.respond_to?(:chat)

    raise Riffer::ArgumentError,
          "#{self.class} takes a Riffer::Providers::OpenAI::Client, not the openai gem's OpenAI::Client; pass " \
          "timeouts, retries and proxies through its connection: (see UPGRADING.md)"
  end

  # @rbs return: Riffer::Config::OpenRouter
  def config_section
    Riffer.config.openrouter
  end

  # @rbs return: Riffer::Providers::OpenAI::Client
  def build_client
    api_key = resolve_setting(:api_key, env: "OPENROUTER_API_KEY")
    unless api_key
      raise Riffer::ArgumentError,
            "OpenRouter requires an API key: pass api_key:, or set config.openrouter.api_key or OPENROUTER_API_KEY"
    end

    Riffer::Providers::OpenAI::Client.new(api_key: api_key, base_url: BASE_URL, label: "OpenRouter")
  end

  # @rbs reasoning: untyped
  # @rbs return: Hash[Symbol, untyped]
  def reasoning_params(reasoning)
    { reasoning: reasoning.is_a?(String) ? { effort: reasoning } : reasoning }
  end

  # OpenRouter exposes the legacy Chat Completions user field rather than
  # safety_identifier.
  #
  # @rbs user_id: String
  # @rbs return: Hash[Symbol, untyped]
  def user_id_params(user_id)
    { user: user_id }
  end

  # @rbs params: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs &on_response_headers: ?(Hash[String, String]) -> void
  # @rbs return: Hash[Symbol, untyped]
  def execute_generate(params, request:, &on_response_headers)
    response_headers = {} #: Hash[String, String]
    keep_headers = lambda do |headers|
      response_headers = headers
      on_response_headers&.call(headers)
    end
    response = super(params, request: request, &keep_headers)
    error = response[:error] #: Hash[Symbol, untyped]?
    return response unless error

    message = "OpenRouter API error (#{error[:code]}): #{error[:message]}"
    raise Riffer::APIError.new(message, body: response.to_json, headers: response_headers)
  end

  # @rbs choice: Hash[Symbol, untyped]
  # @rbs return: String?
  def native_finish_reason(choice)
    choice[:native_finish_reason]
  end

  # @rbs response: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Array[Riffer::Messages::Assistant::ReasoningPart]
  def extract_reasoning(response, request:)
    details = response.dig(:choices, 0, :message, :reasoning_details) || [] #: Array[Hash[Symbol, untyped]]
    details.filter_map { |detail| build_reasoning_part(detail) }
  end

  # @rbs delta: Hash[Symbol, untyped]
  # @rbs accumulated: Hash[untyped, untyped]
  # @rbs return: Array[String]
  def accumulate_reasoning_delta(delta, accumulated)
    details = delta[:reasoning_details] || [] #: Array[Hash[Symbol, untyped]]
    details.each { |detail| accumulate_reasoning_detail(accumulated, detail) }
    details.filter_map { |detail| detail[:text] || detail[:summary] }.reject(&:empty?)
  end

  # @rbs accumulated: Hash[untyped, untyped]
  # @rbs return: Array[Riffer::Messages::Assistant::ReasoningPart]
  def streamed_reasoning(accumulated)
    accumulated.values.filter_map { |detail| build_reasoning_part(detail) }
  end

  # @rbs reasoning: Array[Riffer::Messages::Assistant::ReasoningPart]
  # @rbs return: Hash[Symbol, untyped]
  def reasoning_replay_params(reasoning)
    details = reasoning.filter_map do |part|
      convert_reasoning_part_to_detail(part) if REASONING_FORMATS.include?(part.format)
    end
    details.empty? ? {} : { reasoning_details: details }
  end

  # @rbs detail: Hash[Symbol, untyped]
  # @rbs return: Riffer::Messages::Assistant::ReasoningPart?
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
  #
  # @rbs accumulated: Hash[untyped, untyped]
  # @rbs detail: Hash[Symbol, untyped]
  # @rbs return: void
  def accumulate_reasoning_detail(accumulated, detail)
    entry = accumulated[[detail[:index], detail[:type]]] ||= { type: detail[:type] }
    %i[text summary data].each { |key| (entry[key] ||= +"") << detail[key] if detail[key] }
    %i[signature id format].each { |key| entry[key] = detail[key] if detail[key] }
  end

  # @rbs part: Riffer::Messages::Assistant::ReasoningPart
  # @rbs return: Hash[Symbol, untyped]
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
