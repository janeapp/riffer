# frozen_string_literal: true
# rbs_inline: enabled

require "json"

class Riffer::Agent::Session
  include Enumerable #[Riffer::Messages::Base]

  # Bump only on an incompatible change to the hash shape.
  SCHEMA_VERSION = 1 #: Integer

  # @rbs @callbacks: Array[^(Riffer::Messages::Base) -> void]
  # @rbs @token_usage: Riffer::Providers::TokenUsage?

  attr_reader :messages #: Array[Riffer::Messages::Base] # @dynamic messages

  # Cumulative across every run on this session.
  attr_reader :token_usage #: Riffer::Providers::TokenUsage? # @dynamic token_usage

  # Doesn't repair the history; Riffer::Agent.new does that for a session it's given.
  # Raises Riffer::Agent::Serializer::VersionError on an unsupported +schema_version+.
  #--
  #: (Hash[Symbol, untyped]) -> Riffer::Agent::Session
  def self.from_h(hash)
    unless hash[:schema_version] == SCHEMA_VERSION
      raise Riffer::Agent::Serializer::VersionError,
            "Unsupported session schema_version: #{hash[:schema_version].inspect} " \
            "(this Riffer supports #{SCHEMA_VERSION})"
    end

    usage = hash[:token_usage]
    new(
      messages: Array(hash[:messages]).map { |message| Riffer::Messages::Base.from_hash(message) },
      token_usage: usage && Riffer::Providers::TokenUsage.from_hash(usage),
    )
  end

  #--
  #: (String) -> Riffer::Agent::Session
  def self.from_json(json)
    from_h(JSON.parse(json, symbolize_names: true))
  end

  #--
  #: (?messages: Array[Riffer::Messages::Base], ?token_usage: Riffer::Providers::TokenUsage?) -> void
  def initialize(messages: [], token_usage: nil)
    @messages = messages.dup
    @callbacks = [] #: Array[^(Riffer::Messages::Base) -> void]
    self.token_usage = token_usage
  end

  #--
  #: (Riffer::Providers::TokenUsage?) -> Riffer::Providers::TokenUsage?
  def token_usage=(value)
    unless value.nil? || value.is_a?(Riffer::Providers::TokenUsage)
      raise Riffer::ArgumentError,
            "token_usage must be a Riffer::Providers::TokenUsage or nil, got #{value.class}"
    end
    @token_usage = value
  end

  #--
  #: () -> Hash[Symbol, untyped]
  def to_h
    {
      schema_version: SCHEMA_VERSION,
      messages: @messages.map(&:to_h),
      token_usage: @token_usage&.to_h,
    }
  end

  # The +*+ absorbs JSON's generator-state argument so
  # <tt>JSON.generate(session)</tt> works.
  #--
  #: (*untyped) -> String
  def to_json(*)
    JSON.generate(to_h)
  end

  #--
  #: () { (Riffer::Messages::Base) -> void } -> self
  def on_message(&block)
    raise Riffer::ArgumentError, "on_message requires a block" unless block_given?

    @callbacks << block
    self
  end

  #--
  #: (Riffer::Messages::Base, ?silent: bool) -> Riffer::Messages::Base
  def add(message, silent: false)
    @messages.insert(insertion_index(message), message)
    # +silent+ is for non-inference inputs (e.g. user messages) that subscribers don't expect.
    @callbacks.each { |callback| callback.call(message) } unless silent
    message
  end

  #--
  #: (Array[Riffer::Messages::Base]) -> self
  def set(messages)
    @messages = messages
    self
  end

  #--
  #: () -> self
  def unset
    @messages = []
    self
  end

  #--
  #: (id: String) -> Riffer::Messages::Base?
  def remove(id:)
    idx = @messages.index { |m| m.id == id }
    return nil unless idx

    target = @messages[idx]
    if target.is_a?(Riffer::Messages::Tool)
      raise Riffer::ArgumentError,
            "remove cannot drop a Tool message (would orphan the parent's tool_use); use #update instead"
    end

    if target.is_a?(Riffer::Messages::Assistant) && !target.tool_calls.empty?
      child_ids = target.tool_calls.map(&:call_id)
      @messages.reject! { |m| m.is_a?(Riffer::Messages::Tool) && child_ids.include?(m.tool_call_id) }
      @messages.delete(target)
    else
      @messages.delete_at(idx)
    end
    target
  end

  #--
  #: (?id: String?, ?tool_call_id: String?, **untyped) -> Riffer::Messages::Base
  def update(id: nil, tool_call_id: nil, **attrs)
    raise Riffer::ArgumentError, "update requires either id: or tool_call_id:" if id.nil? && tool_call_id.nil?
    raise Riffer::ArgumentError, "update accepts id: or tool_call_id:, not both" if id && tool_call_id

    idx = if id
            @messages.index { |m| m.id == id }
          else
            @messages.index { |m| m.is_a?(Riffer::Messages::Tool) && m.tool_call_id == tool_call_id }
          end

    unless idx
      key = id ? "id #{id.inspect}" : "tool_call_id #{tool_call_id.inspect}"
      raise Riffer::ArgumentError, "no message found for #{key}"
    end

    old = @messages[idx] #: Riffer::Messages::Base
    replacement = rebuild_message(old, attrs)
    @messages[idx] = replacement
    cascade_dropped_tool_calls(old, replacement)
    replacement
  end

  #--
  #: () -> Array[String]
  def orphaned_tool_call_ids
    result_ids = @messages.filter_map { |m| m.tool_call_id if m.is_a?(Riffer::Messages::Tool) }
    @messages.flat_map do |m|
      next [] unless m.is_a?(Riffer::Messages::Assistant)

      m.tool_calls.reject { |tc| result_ids.include?(tc.call_id) }.map(&:call_id)
    end
  end

  #--
  #: () -> [Riffer::Messages::Assistant?, Array[Riffer::Messages::Assistant::ToolCall]]
  def pending_tool_calls
    last_assistant_idx = @messages.rindex { |m| m.is_a?(Riffer::Messages::Assistant) }
    return [nil, []] unless last_assistant_idx

    assistant = @messages[last_assistant_idx] #: Riffer::Messages::Assistant
    return [assistant, []] if assistant.tool_calls.empty?

    executed_ids = (@messages[(last_assistant_idx + 1)..] || []).filter_map do |m|
      m.tool_call_id if m.is_a?(Riffer::Messages::Tool)
    end

    [assistant, assistant.tool_calls.reject { |tc| executed_ids.include?(tc.call_id) }]
  end

  #--
  #: () -> Array[String]
  def discard_pending_tool_calls
    messages, filled = Repair.fill_orphans(@messages)
    set(messages)
    filled
  end

  #--
  #: () -> Enumerator[Riffer::Messages::Base, self]
  #: () { (Riffer::Messages::Base) -> void } -> untyped
  def each(&block)
    return @messages.each unless block

    @messages.each(&block)
  end

  #--
  #: () -> Integer
  def steps
    @messages.count { |m| m.is_a?(Riffer::Messages::Assistant) }
  end

  #--
  #: () -> Integer
  def steps_since_last_user_message
    since_last_user = @messages.reverse_each.take_while { |m| !m.is_a?(Riffer::Messages::User) }
    since_last_user.count { |m| m.is_a?(Riffer::Messages::Assistant) }
  end

  #--
  #: () -> Riffer::Messages::Assistant?
  def final_assistant_message
    # TODO: Replace with rfind when minimum Ruby is 4.0+
    @messages.reverse_each.find { |m| m.is_a?(Riffer::Messages::Assistant) } #: Riffer::Messages::Assistant?
  end

  private

  # Providers require tool results to directly follow their tool_use, but a
  # resumed turn appends the new user message before pending calls execute.
  #--
  #: (Riffer::Messages::Base) -> Integer
  def insertion_index(message)
    return @messages.length unless message.is_a?(Riffer::Messages::Tool)

    parent_idx = @messages.rindex do |m|
      m.is_a?(Riffer::Messages::Assistant) && m.tool_calls.any? { |tc| tc.call_id == message.tool_call_id }
    end
    return @messages.length unless parent_idx

    parent_idx + 1 + @messages.drop(parent_idx + 1).take_while { |m| m.is_a?(Riffer::Messages::Tool) }.length
  end

  #--
  #: (Riffer::Messages::Base, Riffer::Messages::Base) -> void
  def cascade_dropped_tool_calls(old, replacement)
    return unless old.is_a?(Riffer::Messages::Assistant)
    return unless replacement.is_a?(Riffer::Messages::Assistant)

    removed_ids = old.tool_calls.map(&:call_id) - replacement.tool_calls.map(&:call_id)
    return if removed_ids.empty?

    @messages.reject! { |m| m.is_a?(Riffer::Messages::Tool) && removed_ids.include?(m.tool_call_id) }
  end

  #--
  #: (Riffer::Messages::Base, Hash[Symbol, untyped]) -> Riffer::Messages::Base
  def rebuild_message(old, attrs)
    case old
    when Riffer::Messages::Assistant
      rebuild_assistant(old, attrs)
    when Riffer::Messages::Tool
      Riffer::Messages::Tool.new(
        attrs.fetch(:content, old.content),
        tool_call_id: old.tool_call_id,
        name: attrs.fetch(:name, old.name),
        id: attrs.fetch(:id, old.id),
        error: attrs.fetch(:error, old.error),
        error_type: attrs.fetch(:error_type, old.error_type),
        loaded_tools: attrs.fetch(:loaded_tools, old.loaded_tools),
      )
    when Riffer::Messages::User
      Riffer::Messages::User.new(
        attrs.fetch(:content, old.content),
        id: attrs.fetch(:id, old.id),
        files: attrs.fetch(:files, old.files),
      )
    else
      old.class.new(
        attrs.fetch(:content, old.content),
        id: attrs.fetch(:id, old.id),
      )
    end
  end

  # A +content+, +tool_calls+ or +reasoning+ edit rebuilds the parts in the default order, which
  # drops server tool parts; +parts:+ replaces them as given.
  #--
  #: (Riffer::Messages::Assistant, Hash[Symbol, untyped]) -> Riffer::Messages::Assistant
  def rebuild_assistant(old, attrs)
    options = {
      id: attrs.fetch(:id, old.id),
      token_usage: attrs.fetch(:token_usage, old.token_usage),
      structured_output: attrs.fetch(:structured_output, old.structured_output),
      finish_reason: attrs.fetch(:finish_reason, old.finish_reason),
      finish_reason_raw: attrs.fetch(:finish_reason_raw, old.finish_reason_raw),
      provider_metadata: attrs.fetch(:provider_metadata, old.provider_metadata),
      model: attrs.fetch(:model, old.model),
    } #: Hash[Symbol, untyped]
    field_edit = attrs.key?(:content) || attrs.key?(:tool_calls) || attrs.key?(:reasoning)

    if attrs.key?(:parts) || !field_edit
      return Riffer::Messages::Assistant.new(
        attrs[:content],
        parts: attrs.fetch(:parts, old.parts),
        tool_calls: attrs.fetch(:tool_calls, []),
        reasoning: attrs.fetch(:reasoning, []),
        **options,
      )
    end

    Riffer::Messages::Assistant.new(
      attrs.fetch(:content, old.content),
      tool_calls: attrs.fetch(:tool_calls, old.tool_calls),
      reasoning: attrs.fetch(:reasoning, old.reasoning),
      **options,
    )
  end
end
