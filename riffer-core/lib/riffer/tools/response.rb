# frozen_string_literal: true
# rbs_inline: enabled

require "json"

# Every tool's +call+ must return one.
class Riffer::Tools::Response
  # @rbs @success: bool

  VALID_FORMATS = %i[text json].freeze #: Array[Symbol]

  attr_reader :content #: String # @dynamic content
  attr_reader :error_message #: String? # @dynamic error_message
  attr_reader :error_type #: Symbol? # @dynamic error_type
  attr_reader :loaded_tools #: Array[singleton(Riffer::Tool)] # @dynamic loaded_tools
  attr_reader :token_usage #: Riffer::Providers::TokenUsage? # @dynamic token_usage

  # Kept out of every serialized form so it never reaches an LLM or a message
  # payload.
  attr_reader :exception #: Exception? # @dynamic exception

  #--
  #: (untyped, ?format: Symbol, ?token_usage: Riffer::Providers::TokenUsage?) -> Riffer::Tools::Response
  def self.success(result, format: :text, token_usage: nil)
    unless VALID_FORMATS.include?(format)
      raise Riffer::ArgumentError, "Invalid format: #{format}. Must be one of: #{VALID_FORMATS.join(', ')}"
    end

    content = format == :json ? result.to_json : result.to_s
    new(content: content, success: true, token_usage: token_usage)
  end

  #--
  #: (*untyped, ?token_usage: Riffer::Providers::TokenUsage?, **untyped) -> Riffer::Tools::Response
  def self.text(*results, token_usage: nil, **pairs)
    success(single_result(results, pairs), format: :text, token_usage: token_usage)
  end

  #--
  #: (*untyped, ?token_usage: Riffer::Providers::TokenUsage?, **untyped) -> Riffer::Tools::Response
  def self.json(*results, token_usage: nil, **pairs)
    success(single_result(results, pairs), format: :json, token_usage: token_usage)
  end

  #--
  #: (Array[untyped], Hash[untyped, untyped]) -> untyped
  def self.single_result(results, pairs)
    # Ruby hands +json(name: "Alice")+ over as keywords, because +json+ takes +token_usage:+.
    results = [*results, pairs] unless pairs.empty?
    raise Riffer::ArgumentError, "expected 1 result, got #{results.length}" unless results.length == 1

    results.first
  end
  private_class_method :single_result

  # No text alongside: Anthropic rejects a tool result that mixes +tool_reference+ blocks with text.
  #--
  #: (Array[singleton(Riffer::Tool)], ?token_usage: Riffer::Providers::TokenUsage?) -> Riffer::Tools::Response
  def self.load_tools(tools, token_usage: nil)
    new(content: "", success: true, loaded_tools: tools, token_usage: token_usage)
  end

  #--
  #: (String, ?type: Symbol, ?exception: Exception?, ?token_usage: Riffer::Providers::TokenUsage?) -> Riffer::Tools::Response
  def self.error(message, type: :execution_error, exception: nil, token_usage: nil)
    new(
      content: message,
      success: false,
      error_message: message,
      error_type: type,
      exception: exception,
      token_usage: token_usage,
    )
  end

  #--
  #: () -> bool
  def success? = @success

  #--
  #: () -> bool
  def error? = !@success

  #--
  #: () -> Hash[Symbol, untyped]
  def to_h
    { content: @content, error: @error_message, error_type: @error_type }
  end

  private

  #--
  #: (content: String, success: bool, ?error_message: String?, ?error_type: Symbol?, ?exception: Exception?, ?loaded_tools: Array[singleton(Riffer::Tool)], ?token_usage: Riffer::Providers::TokenUsage?) -> void
  def initialize(
    content:,
    success:,
    error_message: nil,
    error_type: nil,
    exception: nil,
    loaded_tools: [],
    token_usage: nil
  )
    unless token_usage.nil? || token_usage.is_a?(Riffer::Providers::TokenUsage)
      raise Riffer::ArgumentError,
            "token_usage must be a Riffer::Providers::TokenUsage or nil, got #{token_usage.class}"
    end

    @content = content
    @success = success
    @error_message = error_message
    @error_type = error_type
    @exception = exception
    @loaded_tools = loaded_tools
    @token_usage = token_usage
  end
end
