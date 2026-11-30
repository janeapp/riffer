# frozen_string_literal: true
# rbs_inline: enabled

require "digest"
require "json"

module Riffer::Providers::AnthropicCompatible::MessagesAPI::PrefixDigest
  extend self

  THINKING_TYPES = %w[thinking redacted_thinking].freeze #: Array[String]
  private_constant :THINKING_TYPES

  # Claude binds a thinking block to the system prompt, the tools and every message before it, and rejects a replayed
  # block once any of them changes.
  #--
  #: (Hash[Symbol, untyped]) -> String
  def of(params)
    tools = params[:tools] || []
    params[:messages].reduce(seed(params, tools)) { |digest, message| advance(digest, message, tools) }
  end

  # The digest moves on over each message as sent, so thinking produced after riffer started leaving earlier
  # thinking out still matches.
  #--
  #: (Hash[Symbol, untyped], Hash[Integer, Array[String]]) -> [Array[Hash[Symbol, untyped]], Integer]
  def omit_stale_thinking(params, recorded)
    tools = params[:tools] || []
    initial = [seed(params, tools), []] #: [String, Array[Hash[Symbol, untyped]]]

    _digest, messages = params[:messages].each_with_index.reduce(initial) do |(digest, sent), (message, index)|
      stale = recorded.fetch(index, []).any? { |recorded_digest| recorded_digest != digest }
      kept = stale ? without_thinking(message) : message
      [advance(digest, kept, tools), [*sent, kept]]
    end

    [messages, thinking_count(params[:messages]) - thinking_count(messages)]
  end

  private

  # A deferred tool doesn't count until a tool_reference names it.
  #--
  #: (Hash[Symbol, untyped], Array[Hash[Symbol, untyped]]) -> String
  def seed(params, tools)
    sha(canonical({ system: params[:system], tools: tools.reject { |tool| tool[:defer_loading] } }, tools))
  end

  #--
  #: (String, Hash[Symbol, untyped], Array[Hash[Symbol, untyped]]) -> String
  def advance(digest, message, tools)
    sha(digest + canonical(message, tools))
  end

  #--
  #: (Hash[Symbol, untyped]) -> Hash[Symbol, untyped]
  def without_thinking(message)
    message.merge(content: message[:content].reject { |block| thinking?(block) })
  end

  #--
  #: (Array[Hash[Symbol, untyped]]) -> Integer
  def thinking_count(messages)
    messages.sum { |message| message[:role] == "assistant" ? message[:content].count { |block| thinking?(block) } : 0 }
  end

  #--
  #: (Hash[Symbol, untyped]) -> bool
  def thinking?(block)
    THINKING_TYPES.include?(block[:type])
  end

  #--
  #: (untyped, Array[Hash[Symbol, untyped]]) -> String
  def canonical(value, tools)
    JSON.generate(normalize(value, tools))
  end

  # The API's check ignores key order and cache_control, and expands a tool_reference into the definition it names,
  # so a change to that definition counts from there.
  #--
  #: (untyped, Array[Hash[Symbol, untyped]]) -> untyped
  def normalize(value, tools)
    case value
    when Hash
      if value[:type] == "tool_reference"
        definition = tools.find { |tool| tool[:name] == value[:tool_name] }
        return { tool: normalize(definition, tools), type: "tool_reference" }
      end

      value.except(:cache_control).sort_by { |key, _| key.to_s }.to_h { |key, inner| [key, normalize(inner, tools)] }
    when Array then value.map { |inner| normalize(inner, tools) }
    else value
    end
  end

  #--
  #: (String) -> String
  def sha(string)
    Digest::SHA256.hexdigest(string)
  end
end
