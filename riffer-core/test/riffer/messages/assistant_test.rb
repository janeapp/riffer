# frozen_string_literal: true

require "test_helper"

describe Riffer::Messages::Assistant do
  describe "#role" do
    it "returns assistant" do
      message = Riffer::Messages::Assistant.new("I can help")

      expect(message.role).must_equal :assistant
    end
  end

  describe ".from_hash" do
    it "builds an Assistant message with its nested parts" do
      message = Riffer::Messages::Assistant.from_hash(
        {
          role: "assistant",
          content: "Let me search",
          id: "a-1",
          tool_calls: [{ call_id: "c1", name: "search", arguments: "{}" }],
          reasoning: [{ type: "text", text: "Thinking" }],
          structured_output: { answer: 42 },
          finish_reason: "tool_calls",
          finish_reason_raw: "tool_use",
        },
      )

      expect(message).must_be_instance_of Riffer::Messages::Assistant
      expect(message.id).must_equal "a-1"
      expect(message.tool_calls.first).must_be_instance_of Riffer::Messages::Assistant::ToolCall
      expect(message.reasoning.first).must_be_instance_of Riffer::Messages::Assistant::ReasoningPart
      expect(message.structured_output).must_equal({ answer: 42 })
      expect(message.finish_reason).must_equal :tool_calls
      expect(message.finish_reason_raw).must_equal "tool_use"
    end

    it "defaults optional fields when absent" do
      message = Riffer::Messages::Assistant.from_hash({ role: "assistant", content: "Hi" })

      expect(message.tool_calls).must_equal []
      expect(message.reasoning).must_equal []
      expect(message.structured_output).must_be_nil
      expect(message.finish_reason).must_be_nil
    end

    it "returns an Assistant message unchanged" do
      message = Riffer::Messages::Assistant.new("Hi")

      expect(Riffer::Messages::Assistant.from_hash(message)).must_be_same_as message
    end

    it "round-trips token_usage through to_h" do
      usage = Riffer::Providers::TokenUsage.new(input_tokens: 100, output_tokens: 50, cost: 0.42)
      message = Riffer::Messages::Assistant.new("I can help", token_usage: usage)

      rebuilt = Riffer::Messages::Assistant.from_hash(message.to_h)

      expect(rebuilt.token_usage).must_be_instance_of Riffer::Providers::TokenUsage
      expect(rebuilt.token_usage.to_h).must_equal usage.to_h
    end

    it "raises ArgumentError on an unknown finish_reason" do
      expect { Riffer::Messages::Assistant.from_hash({ content: "Hi", finish_reason: "bogus" }) }.must_raise(Riffer::ArgumentError)
    end

    it "round-trips every attribute through to_h" do
      message = Riffer::Messages::Assistant.new(
        id: "a-1",
        parts: [
          Riffer::Messages::Assistant::TextPart.new("Let me search", data: "{}", format: "mock-v1"),
          Riffer::Messages::Assistant::ServerToolPart.new(name: "web_search", kind: :call, data: "{}",
                                                          format: "mock-v1",),
          Riffer::Messages::Assistant::ReasoningPart.new(type: :text, text: "Thinking"),
          Riffer::Messages::Assistant::ToolCall.new(call_id: "c1", name: "search", arguments: "{}"),
        ],
        token_usage: Riffer::Providers::TokenUsage.new(input_tokens: 100, output_tokens: 50, cost: 0.42),
        structured_output: { answer: 42 },
        finish_reason: :tool_calls,
        finish_reason_raw: "tool_use",
        provider_metadata: { "upstream" => "us-east-1" },
        model: "claude-haiku-4-5-20251001",
      )

      assert_round_trips message, omitted: %i[tool_calls reasoning]
    end

    it "reads provider_metadata with symbol keys back as string keys" do
      message = Riffer::Messages::Assistant.from_hash({ content: "Hi", provider_metadata: { upstream: "us-east-1" } })

      expect(message.provider_metadata).must_equal({ "upstream" => "us-east-1" })
    end

    it "defaults provider_metadata to an empty hash when absent" do
      message = Riffer::Messages::Assistant.from_hash({ role: "assistant", content: "Hi" })

      expect(message.provider_metadata).must_equal({})
    end

    it "builds the parts from the old keys when the hash has no parts" do
      message = Riffer::Messages::Assistant.from_hash(
        {
          role: "assistant",
          content: "Hi",
          tool_calls: [{ call_id: "c1", name: "search", arguments: "{}" }],
          reasoning: [{ type: "text", text: "Thinking" }],
        },
      )

      expect(message.parts.map(&:class)).must_equal [
        Riffer::Messages::Assistant::ReasoningPart,
        Riffer::Messages::Assistant::TextPart,
        Riffer::Messages::Assistant::ToolCall,
      ]
    end

    it "reads parts in their stored order" do
      message = Riffer::Messages::Assistant.from_hash(
        {
          role: "assistant",
          parts: [
            { part: "text", text: "Let me check." },
            { part: "server_tool", name: "web_search", kind: "call", data: "{}" },
            { part: "reasoning", type: "text", text: "Thinking" },
            { part: "tool_call", call_id: "c1", name: "search", arguments: "{}" },
          ],
        },
      )

      expect(message.parts.map(&:class)).must_equal [
        Riffer::Messages::Assistant::TextPart,
        Riffer::Messages::Assistant::ServerToolPart,
        Riffer::Messages::Assistant::ReasoningPart,
        Riffer::Messages::Assistant::ToolCall,
      ]
      expect(message.content).must_equal "Let me check."
      expect(message.reasoning_text).must_equal "Thinking"
    end

    it "raises Riffer::ArgumentError on a hash that has parts and content, tool_calls or reasoning" do
      parts = [{ part: "text", text: "Hi" }]

      [
        { content: "Hi" },
        { tool_calls: [{ call_id: "c1", name: "search", arguments: "{}" }] },
        { reasoning: [{ type: "text", text: "Thinking" }] },
      ].each do |old_keys|
        expect do
          Riffer::Messages::Assistant.from_hash({ role: "assistant", parts: parts, **old_keys })
        end.must_raise Riffer::ArgumentError
      end
    end

    it "accepts parts next to nil content and empty tool_calls and reasoning" do
      message = Riffer::Messages::Assistant.from_hash(
        { role: "assistant", content: nil, tool_calls: [], reasoning: [], parts: [{ part: "text", text: "Hi" }] },
      )

      expect(message.content).must_equal "Hi"
    end

    it "raises Riffer::ArgumentError on an unknown part tag" do
      expect do
        Riffer::Messages::Assistant.from_hash({ role: "assistant", parts: [{ part: "image" }] })
      end.must_raise Riffer::ArgumentError
    end
  end

  describe "#parts" do
    let(:reasoning) { Riffer::Messages::Assistant::ReasoningPart.new(type: :text, text: "Thinking") }
    let(:tool_call) { Riffer::Messages::Assistant::ToolCall.new(call_id: "c1", name: "search", arguments: "{}") }
    let(:server_tool) do
      Riffer::Messages::Assistant::ServerToolPart.new(name: "web_search", kind: :call, data: "{}", format: "mock-v1")
    end

    it "builds reasoning, then the content, then tool calls without parts:" do
      message = Riffer::Messages::Assistant.new("Hi", tool_calls: [tool_call], reasoning: [reasoning])

      expect(message.parts).must_equal [reasoning, Riffer::Messages::Assistant::TextPart.new("Hi"), tool_call]
    end

    it "has no text part for empty content" do
      expect(Riffer::Messages::Assistant.new("", tool_calls: [tool_call]).parts).must_equal [tool_call]
    end

    it "derives content, tool_calls and reasoning from the parts" do
      message = Riffer::Messages::Assistant.new(
        parts: [
          Riffer::Messages::Assistant::TextPart.new("Let me check. "),
          server_tool,
          reasoning,
          Riffer::Messages::Assistant::TextPart.new("Ruby 4.0.9."),
          tool_call,
        ],
      )

      expect(message.content).must_equal "Let me check. Ruby 4.0.9."
      expect(message.tool_calls).must_equal [tool_call]
      expect(message.reasoning).must_equal [reasoning]
    end

    it "doesn't count server tool parts as reasoning" do
      message = Riffer::Messages::Assistant.new(parts: [server_tool, Riffer::Messages::Assistant::TextPart.new("Hi")])

      expect(message.reasoning?).must_equal false
    end

    it "raises Riffer::ArgumentError when parts: comes with content, tool_calls: or reasoning:" do
      parts = [Riffer::Messages::Assistant::TextPart.new("Hi")]

      expect { Riffer::Messages::Assistant.new("Hi", parts: parts) }.must_raise Riffer::ArgumentError
      expect { Riffer::Messages::Assistant.new(parts: parts, tool_calls: [tool_call]) }.must_raise Riffer::ArgumentError
      expect { Riffer::Messages::Assistant.new(parts: parts, reasoning: [reasoning]) }.must_raise Riffer::ArgumentError
    end
  end

  describe "#token_usage" do
    it "returns nil by default" do
      message = Riffer::Messages::Assistant.new("I can help")

      expect(message.token_usage).must_be_nil
    end

    it "returns usage when provided" do
      usage = Riffer::Providers::TokenUsage.new(input_tokens: 100, output_tokens: 50)
      message = Riffer::Messages::Assistant.new("I can help", token_usage: usage)

      expect(message.token_usage).must_equal usage
    end
  end

  describe "#structured_output?" do
    it "returns false by default" do
      message = Riffer::Messages::Assistant.new("I can help")

      expect(message.structured_output?).must_equal false
    end

    it "returns true when structured_output is provided" do
      message = Riffer::Messages::Assistant.new(
        '{"sentiment":"positive"}',
        structured_output: { sentiment: "positive" },
      )

      expect(message.structured_output?).must_equal true
    end
  end

  describe "#structured_output" do
    it "returns nil when not provided" do
      message = Riffer::Messages::Assistant.new('{"sentiment":"positive"}')

      expect(message.structured_output).must_be_nil
    end

    it "returns the stored hash" do
      message = Riffer::Messages::Assistant.new(
        '{"sentiment":"positive"}',
        structured_output: { sentiment: "positive" },
      )

      expect(message.structured_output).must_equal({ sentiment: "positive" })
    end
  end

  describe "#has_tool_calls?" do
    it "returns false when tool_calls is empty" do
      message = Riffer::Messages::Assistant.new("hi")

      expect(message.has_tool_calls?).must_equal false
    end

    it "returns true when tool_calls is non-empty" do
      tool_call = Riffer::Messages::Assistant::ToolCall.new(call_id: "c1", name: "t", arguments: "{}")
      message = Riffer::Messages::Assistant.new("", tool_calls: [tool_call])

      expect(message.has_tool_calls?).must_equal true
    end
  end

  describe "#provider_metadata" do
    it "names classes rather than values when rejecting it" do
      error = expect { Riffer::Messages::Assistant.new("Hi", provider_metadata: { "a" => "s3cret", "b" => 2 }) }.
        must_raise(Riffer::ArgumentError)

      expect(error.message).must_include "Integer"
      expect(error.message).wont_include "s3cret"
    end

    it "defaults to an empty hash" do
      expect(Riffer::Messages::Assistant.new("Hi").provider_metadata).must_equal({})
    end

    it "is a frozen copy of the given hash" do
      metadata = { "upstream" => "us-east-1" }
      message = Riffer::Messages::Assistant.new("Hi", provider_metadata: metadata)
      metadata["upstream"] = "eu-west-1"

      expect(message.provider_metadata).must_equal({ "upstream" => "us-east-1" })
      expect(message.provider_metadata).must_be :frozen?
    end

    it "copies each value, leaving the caller's strings unfrozen" do
      region = +"us-east-1"
      message = Riffer::Messages::Assistant.new("Hi", provider_metadata: { "upstream" => region })
      region.replace("eu-west-1")

      expect(message.provider_metadata).must_equal({ "upstream" => "us-east-1" })
      expect(message.to_h[:provider_metadata]).must_equal({ "upstream" => "us-east-1" })
      expect(message.provider_metadata["upstream"]).must_be :frozen?
    end

    it "raises ArgumentError on a non-String key or value" do
      expect { Riffer::Messages::Assistant.new("Hi", provider_metadata: { upstream: "us-east-1" }) }.must_raise(Riffer::ArgumentError)
      expect { Riffer::Messages::Assistant.new("Hi", provider_metadata: { "attempt" => 2 }) }.must_raise(Riffer::ArgumentError)
    end
  end

  describe "#+" do
    it "concatenates content" do
      a = Riffer::Messages::Assistant.new("Part one")
      b = Riffer::Messages::Assistant.new("Part two")

      result = a + b

      expect(result.content).must_equal "Part one\n\nPart two"
    end

    it "returns an Assistant message" do
      a = Riffer::Messages::Assistant.new("Part one")
      b = Riffer::Messages::Assistant.new("Part two")

      result = a + b

      expect(result).must_be_instance_of Riffer::Messages::Assistant
    end

    it "combines tool calls from both messages" do
      tc_a = Riffer::Messages::Assistant::ToolCall.new(call_id: "1", name: "foo", arguments: "{}")
      tc_b = Riffer::Messages::Assistant::ToolCall.new(call_id: "2", name: "bar", arguments: "{}")
      a = Riffer::Messages::Assistant.new("First", tool_calls: [tc_a])
      b = Riffer::Messages::Assistant.new("Second", tool_calls: [tc_b])

      result = a + b

      expect(result.tool_calls).must_equal [tc_a, tc_b]
    end

    it "discards token_usage and structured_output" do
      usage = Riffer::Providers::TokenUsage.new(input_tokens: 10, output_tokens: 5)
      a = Riffer::Messages::Assistant.new("First", token_usage: usage, structured_output: { key: "val" })
      b = Riffer::Messages::Assistant.new("Second")

      result = a + b

      expect(result.token_usage).must_be_nil
      expect(result.structured_output).must_be_nil
    end

    it "merges provider_metadata, the right-hand message winning on a shared key" do
      a = Riffer::Messages::Assistant.new("First", provider_metadata: { "upstream" => "us-east-1", "zone" => "a" })
      b = Riffer::Messages::Assistant.new("Second", provider_metadata: { "upstream" => "eu-west-1" })

      result = a + b

      expect(result.provider_metadata).must_equal({ "upstream" => "eu-west-1", "zone" => "a" })
    end

    it "merges provider_metadata when either message has parts its fields can't rebuild" do
      search = Riffer::Messages::Assistant::ServerToolPart.new(name: "web_search", kind: :call, data: "{}")
      a = Riffer::Messages::Assistant.new(parts: [search], provider_metadata: { "upstream" => "us-east-1" })
      b = Riffer::Messages::Assistant.new("Second")

      result = a + b

      expect(result.provider_metadata).must_equal({ "upstream" => "us-east-1" })
    end

    it "keeps each message's parts in order when either has parts its fields can't rebuild" do
      search = Riffer::Messages::Assistant::ServerToolPart.new(name: "web_search", kind: :call, data: "{}")
      a = Riffer::Messages::Assistant.new(parts: [search, Riffer::Messages::Assistant::TextPart.new("First")])
      b = Riffer::Messages::Assistant.new("Second")

      result = a + b

      expect(result.parts).must_equal [
        search,
        Riffer::Messages::Assistant::TextPart.new("First"),
        Riffer::Messages::Assistant::TextPart.new("\n\n"),
        Riffer::Messages::Assistant::TextPart.new("Second"),
      ]
      expect(result.content).must_equal "First\n\nSecond"
    end
  end

  describe "#to_h" do
    it "writes every part tagged and in order, in place of content, tool_calls and reasoning" do
      message = Riffer::Messages::Assistant.new(
        id: "a-1",
        parts: [
          Riffer::Messages::Assistant::TextPart.new("Hi", data: "{}", format: "mock-v1"),
          Riffer::Messages::Assistant::ServerToolPart.new(name: "web_search", kind: :call, data: "{}"),
          Riffer::Messages::Assistant::ReasoningPart.new(type: :text, text: "Thinking"),
          Riffer::Messages::Assistant::ToolCall.new(call_id: "c1", name: "test", arguments: "{}"),
        ],
      )

      expect(message.to_h).must_equal(
        {
          role: :assistant,
          id: "a-1",
          parts: [
            { part: :text, text: "Hi", data: "{}", format: "mock-v1" },
            { part: :server_tool, name: "web_search", kind: :call, data: "{}" },
            { part: :reasoning, type: :text, text: "Thinking" },
            { part: :tool_call, call_id: "c1", name: "test", arguments: "{}" },
          ],
        },
      )
    end

    it "writes a content-only message as one text part" do
      message = Riffer::Messages::Assistant.new("Hi")

      expect(message.to_h).must_equal({ role: :assistant, parts: [{ part: :text, text: "Hi" }] })
    end

    it "includes usage when provided" do
      usage = Riffer::Providers::TokenUsage.new(input_tokens: 100, output_tokens: 50)
      message = Riffer::Messages::Assistant.new("I can help", token_usage: usage)

      expect(message.to_h[:token_usage]).must_equal({ input_tokens: 100, output_tokens: 50 })
    end

    it "includes provider_metadata when not empty" do
      message = Riffer::Messages::Assistant.new("Hi", provider_metadata: { "upstream" => "us-east-1" })

      expect(message.to_h[:provider_metadata]).must_equal({ "upstream" => "us-east-1" })
    end

    it "omits provider_metadata when empty" do
      expect(Riffer::Messages::Assistant.new("Hi").to_h.key?(:provider_metadata)).must_equal false
    end

    it "excludes usage when nil" do
      message = Riffer::Messages::Assistant.new("No usage")

      expect(message.to_h.key?(:usage)).must_equal false
    end

    it "includes structured_output when present" do
      message = Riffer::Messages::Assistant.new(
        '{"sentiment":"positive"}',
        structured_output: { sentiment: "positive" },
      )

      expect(message.to_h[:structured_output]).must_equal({ sentiment: "positive" })
    end

    it "excludes structured_output when nil" do
      message = Riffer::Messages::Assistant.new("No structured output")

      expect(message.to_h.key?(:structured_output)).must_equal false
    end

    it "includes finish_reason when present" do
      message = Riffer::Messages::Assistant.new("Done", finish_reason: :stop)

      expect(message.to_h[:finish_reason]).must_equal :stop
    end

    it "includes finish_reason_raw when present" do
      message = Riffer::Messages::Assistant.new("Done", finish_reason: :stop, finish_reason_raw: "end_turn")

      expect(message.to_h[:finish_reason_raw]).must_equal "end_turn"
    end

    it "excludes finish_reason_raw when nil" do
      message = Riffer::Messages::Assistant.new("Done", finish_reason: :stop)

      expect(message.to_h.key?(:finish_reason_raw)).must_equal false
    end

    it "excludes finish_reason when nil" do
      message = Riffer::Messages::Assistant.new("No finish reason")

      expect(message.to_h.key?(:finish_reason)).must_equal false
    end
  end

  describe "#finish_reason" do
    it "exposes the normalized finish reason" do
      message = Riffer::Messages::Assistant.new("Truncated", finish_reason: :length)

      expect(message.finish_reason).must_equal :length
    end

    it "defaults to nil" do
      message = Riffer::Messages::Assistant.new("No finish reason")

      expect(message.finish_reason).must_be_nil
    end

    it "accepts context_window and malformed_output" do
      reasons = %i[context_window malformed_output].map do |reason|
        Riffer::Messages::Assistant.new("Cut", finish_reason: reason).finish_reason
      end

      expect(reasons).must_equal %i[context_window malformed_output]
    end

    it "raises on a value outside the normalized vocabulary" do
      error = expect { Riffer::Messages::Assistant.new("Bad", finish_reason: :bogus) }.must_raise(Riffer::ArgumentError)
      expect(error.message).must_include ":bogus"
    end
  end
  describe "reasoning" do
    let(:text_part) { Riffer::Messages::Assistant::ReasoningPart.new(type: :text, text: "Step one", format: "mock-v1") }
    let(:summary_part) { Riffer::Messages::Assistant::ReasoningPart.new(type: :summary, text: "Step two", format: "mock-v1") }
    let(:encrypted_part) { Riffer::Messages::Assistant::ReasoningPart.new(type: :encrypted, data: "ciphertext", format: "mock-v1") }

    it "defaults to no parts" do
      message = Riffer::Messages::Assistant.new("Answer")

      expect(message.reasoning).must_equal []
      expect(message.reasoning?).must_equal false
    end

    it "stores the parts in order" do
      message = Riffer::Messages::Assistant.new("Answer", reasoning: [text_part, encrypted_part])

      expect(message.reasoning).must_equal [text_part, encrypted_part]
      expect(message.reasoning?).must_equal true
    end

    it "joins text and summary parts in reasoning_text" do
      message = Riffer::Messages::Assistant.new("Answer", reasoning: [text_part, summary_part, encrypted_part])

      expect(message.reasoning_text).must_equal "Step one\n\nStep two"
    end

    it "returns nil from reasoning_text when no part carries text" do
      message = Riffer::Messages::Assistant.new("Answer", reasoning: [encrypted_part])

      expect(message.reasoning_text).must_be_nil
    end

    it "returns nil from reasoning_text when there are no parts" do
      message = Riffer::Messages::Assistant.new("Answer")

      expect(message.reasoning_text).must_be_nil
    end

    it "includes the parts in to_h" do
      message = Riffer::Messages::Assistant.new("Answer", reasoning: [text_part])

      expect(message.to_h[:parts]).must_equal [
        { part: :reasoning, type: :text, text: "Step one", format: "mock-v1" },
        { part: :text, text: "Answer" },
      ]
    end

    it "round-trips through to_h and from_hash" do
      message = Riffer::Messages::Assistant.new("Answer", reasoning: [text_part, encrypted_part])

      rebuilt = Riffer::Messages::Base.from_hash(message.to_h)

      expect(rebuilt.reasoning).must_equal [text_part, encrypted_part]
    end

    it "concatenates the parts when merging messages" do
      first = Riffer::Messages::Assistant.new("One", reasoning: [text_part])
      second = Riffer::Messages::Assistant.new("Two", reasoning: [summary_part])

      expect((first + second).reasoning).must_equal [text_part, summary_part]
    end
  end
end
