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
  def global_client
    Riffer.config.openrouter.client
  end

  #--
  #: () -> untyped
  def build_client
    api_key = Riffer.config.openrouter.api_key || ENV.fetch("OPENROUTER_API_KEY", nil)
    # Pass a nil api_key rather than omitting it: an omitted key lets the SDK
    # fall back to OPENAI_API_KEY and send an OpenAI credential to OpenRouter.
    ::OpenAI::Client.new(api_key: api_key, base_url: BASE_URL)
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
  #: (Hash[Symbol, untyped]) -> untyped
  def execute_generate(params)
    response = super
    error = response[:error] #: Hash[Symbol, untyped]?
    return response unless error

    raise Riffer::APIError.new("OpenRouter API error (#{error[:code]}): #{error[:message]}", body: response.to_json)
  end

  #--
  #: (untyped) -> untyped
  def native_finish_reason(choice)
    choice.to_h[:native_finish_reason]
  end

  #--
  #: (untyped) -> Array[Riffer::Messages::Assistant::ReasoningPart]
  def extract_reasoning(response)
    typed_response = response #: OpenAI::Models::Chat::ChatCompletion
    message = typed_response.choices.first&.message
    # The openai gem's typed models strip fields outside OpenAI's spec, so
    # +reasoning_details+ is only reachable through the model's raw data hash.
    details = message && message.to_h[:reasoning_details] #: Array[Hash[Symbol, untyped]]?
    (details || []).filter_map { |detail| build_reasoning_part(detail) }
  end

  #--
  #: (untyped, Hash[untyped, untyped]) -> Array[String]
  def accumulate_reasoning_delta(delta, accumulated)
    details = delta.to_h[:reasoning_details] || []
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
