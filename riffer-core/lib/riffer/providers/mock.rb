# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Providers::Mock < Riffer::Providers::Base
  # @rbs @responses: Array[Hash[Symbol, untyped]]
  # @rbs @current_index: Integer
  # @rbs @stubbed_responses: Array[Hash[Symbol, untyped]]

  # @rbs model: String?
  # @rbs return: singleton(Riffer::Skills::Adapter)
  def self.skills_adapter(model = nil)
    # Mirrors the adapter a real Claude provider picks.
    return Riffer::Skills::XmlAdapter if model&.include?("claude")

    Riffer::Skills::MarkdownAdapter
  end

  # @rbs return: String
  def self.semconv_provider_name
    "mock"
  end

  attr_reader :calls #: Array[Hash[Symbol, untyped]] # @dynamic calls

  # @rbs responses: Array[Hash[Symbol, untyped]]
  # @rbs catalog: Riffer::Catalog?
  # @rbs return: void
  def initialize(responses: [], catalog: nil)
    super(catalog: catalog)
    @responses = responses.map { |r| normalize_response(r) }
    @current_index = 0
    @calls = []
    @stubbed_responses = []
  end

  # @rbs content: String
  # @rbs tool_calls: Array[Hash[Symbol, untyped]]
  # @rbs token_usage: Riffer::Providers::TokenUsage?
  # @rbs finish_reason: Symbol?
  # @rbs reasoning: Array[Hash[Symbol, untyped] | Riffer::Messages::Assistant::ReasoningPart]
  # @rbs model: String?
  # @rbs return: void
  def stub_response(content, tool_calls: [], token_usage: nil, finish_reason: nil, reasoning: [], model: nil)
    @stubbed_responses << normalize_response(
      content: content,
      tool_calls: tool_calls,
      token_usage: token_usage,
      finish_reason: finish_reason,
      reasoning: reasoning,
      model: model,
    )
  end

  # @rbs return: void
  def clear_stubs
    @stubbed_responses = []
  end

  private

  # @rbs response: Hash[Symbol, untyped]
  # @rbs return: Hash[Symbol, untyped]
  def normalize_response(response)
    formatted_tool_calls = (response[:tool_calls] || []).map.with_index do |tc, idx|
      next tc if tc.is_a?(Riffer::Messages::Assistant::ToolCall)

      Riffer::Messages::Assistant::ToolCall.new(
        call_id: tc[:call_id] || tc[:id] || "mock_call_#{idx}",
        name: tc[:name],
        arguments: tc[:arguments].is_a?(String) ? tc[:arguments] : tc[:arguments].to_json,
      )
    end
    {
      role: response[:role] || "assistant",
      content: response[:content] || "",
      tool_calls: formatted_tool_calls,
      reasoning: (response[:reasoning] || []).map { |part| Riffer::Messages::Assistant::ReasoningPart.from_hash(part) },
      token_usage: response[:token_usage],
      finish_reason: response[:finish_reason] || (formatted_tool_calls.empty? ? :stop : :tool_calls),
      model: response[:model],
    }
  end

  # Never raises, so test suites can set +reasoning+ without catalog entries.
  #
  # @rbs (Symbol _level) -> Hash[Symbol, untyped]
  def default_reasoning_options(_level)
    {}
  end

  # @rbs request: Riffer::Providers::Request
  # @rbs return: Hash[Symbol, untyped]
  def build_request_params(request)
    options = request.options
    web_search = options[:web_search]
    @calls << { messages: request.messages.map(&:to_h), model: request.model, **options.except(:web_search) }
    response = next_response
    response[:web_search] = web_search if web_search
    { response: response }
  end

  # @rbs params: Hash[Symbol, untyped]
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Hash[Symbol, untyped]
  def execute_generate(params, request:)
    params[:response]
  end

  # @rbs response: untyped
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Riffer::Providers::TokenUsage?
  def extract_token_usage(response, request:)
    usage = response[:token_usage]
    usage && apply_pricing(usage, request.model)
  end

  # @rbs response: untyped
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Riffer::Providers::FinishReason?
  def extract_finish_reason(response, request:)
    return nil unless response.is_a?(Hash)

    reason = response[:finish_reason]
    reason ? Riffer::Providers::FinishReason.new(reason: reason) : nil
  end

  # @rbs response: untyped
  # @rbs request: Riffer::Providers::Request
  # @rbs return: String?
  def extract_model(response, request:)
    response[:model]
  end

  # @rbs response: untyped
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Array[Riffer::Messages::Assistant::ReasoningPart]
  def extract_reasoning(response, request:)
    response[:reasoning] || []
  end

  # @rbs response: untyped
  # @rbs request: Riffer::Providers::Request
  # @rbs return: String
  def extract_content(response, request:)
    response.is_a?(Hash) ? (response[:content] || "") : response.content
  end

  # @rbs response: untyped
  # @rbs request: Riffer::Providers::Request
  # @rbs return: Array[Riffer::Messages::Assistant::ToolCall]
  def extract_tool_calls(response, request:)
    response.is_a?(Hash) ? (response[:tool_calls] || []) : response.tool_calls
  end

  # @rbs params: Hash[Symbol, untyped]
  # @rbs yielder: Riffer::Providers::_EventSink
  # @rbs request: Riffer::Providers::Request
  # @rbs return: void
  def execute_stream(params, yielder, request:)
    response = params[:response]
    full_content = response[:content] || ""
    tool_calls = response[:tool_calls] || []
    token_usage = response[:token_usage]
    web_search = response[:web_search]
    reasoning = response[:reasoning] || []

    if web_search
      yielder << Riffer::StreamEvents::WebSearchStatus.new("in_progress")
      yielder << Riffer::StreamEvents::WebSearchStatus.new("searching", query: "mock search query")
      yielder << Riffer::StreamEvents::WebSearchStatus.new("open_page", url: "https://example.com")
      yielder << Riffer::StreamEvents::WebSearchStatus.new("completed")
      yielder << Riffer::StreamEvents::WebSearchDone.new(
        "mock search query",
        sources: [{ title: "Example", url: "https://example.com" }],
      )
    end

    reasoning.each do |part|
      text = part.text
      yielder << Riffer::StreamEvents::ReasoningDelta.new(text) if text
      yielder << Riffer::StreamEvents::ReasoningDone.new(part)
    end

    unless full_content.empty?
      content_parts = full_content.split(". ").map { |part| part + (part.end_with?(".") ? "" : ".") }
      content_parts.each do |part|
        yielder << Riffer::StreamEvents::TextDelta.new("#{part} ")
      end
    end

    tool_calls.each do |tc|
      yielder << Riffer::StreamEvents::ToolCallDelta.new(
        item_id: tc.call_id,
        name: tc.name,
        arguments_delta: tc.arguments,
      )
      yielder << Riffer::StreamEvents::ToolCallDone.new(
        item_id: tc.call_id,
        call_id: tc.call_id,
        name: tc.name,
        arguments: tc.arguments,
      )
    end

    yielder << Riffer::StreamEvents::TextDone.new(full_content)
    finish_reason = extract_finish_reason(response, request: request)
    yield_finish_reason(yielder, finish_reason, model: extract_model(response, request: request))
    return unless token_usage

    yielder << Riffer::StreamEvents::TokenUsageDone.new(token_usage: apply_pricing(token_usage, request.model))
  end

  # @rbs return: Hash[Symbol, untyped]
  def next_response
    if @stubbed_responses.any?
      @stubbed_responses.shift
    elsif @current_index < @responses.size
      response = @responses[@current_index]
      @current_index += 1
      response
    else
      normalize_response(content: "Mock response")
    end
  end
end
