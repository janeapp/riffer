# frozen_string_literal: true

require "test_helper"

describe Riffer::Providers::AnthropicCompatible::MessagesAPI::PrefixDigest do
  let(:digest) { Riffer::Providers::AnthropicCompatible::MessagesAPI::PrefixDigest }

  def tool(name, description, deferred: false)
    definition = { name: name, description: description, input_schema: { type: "object", properties: {} } }
    deferred ? definition.merge(defer_loading: true) : definition
  end

  def thinking(signature) = { type: "thinking", thinking: "Reasoning", signature: signature }
  def tool_use(id, name) = { type: "tool_use", id: id, name: name, input: {} }
  def tool_result(id, content) = { role: "user", content: [{ type: "tool_result", tool_use_id: id, content: content }] }
  def reword(tools, name, description) = tools.map { |t| t[:name] == name ? t.merge(description: description) : t }

  let(:tools) do
    [
      tool("get_weather", "Gets the weather."),
      tool("find_tools", "Loads more tools."),
      tool("list_events", "Lists calendar events.", deferred: true),
      tool("unused_tool", "A tool nobody loads.", deferred: true),
    ]
  end
  let(:system) { [{ type: "text", text: "You are a careful assistant." }] }
  let(:weather_result_index) { 2 }
  let(:load_index) { 6 }
  let(:messages) do
    [
      { role: "user", content: "What's the weather in Paris?" },
      { role: "assistant", content: [thinking("sig-1"), tool_use("toolu_1", "get_weather")] },
      tool_result("toolu_1", "Sunny, 21C"),
      { role: "assistant", content: [thinking("sig-2"), { type: "text", text: "Sunny." }] },
      { role: "user", content: "Load the calendar tools." },
      { role: "assistant", content: [thinking("sig-3"), tool_use("toolu_2", "find_tools")] },
      tool_result("toolu_2", [{ type: "tool_reference", tool_name: "list_events" }]),
      { role: "assistant", content: [thinking("sig-4"), tool_use("toolu_3", "list_events")] },
      tool_result("toolu_3", "Lunch at noon."),
      { role: "assistant", content: [thinking("sig-5"), { type: "text", text: "Lunch clashes." }] },
      { role: "user", content: "Thanks, that's all." },
    ]
  end

  def params(messages: self.messages, tools: self.tools, system: self.system)
    { model: "claude-x", max_tokens: 1024, system: system, tools: tools, messages: messages }
  end

  # Each assistant message's thinking recorded against the request that produced it.
  let(:recorded) do
    messages.each_index.select { |index| messages[index][:role] == "assistant" }.to_h do |index|
      [index, [digest.of(params(messages: messages.take(index)))]]
    end
  end

  def stale_indexes(request, recorded = self.recorded)
    sent, = digest.omit_stale_thinking(request, recorded)
    request[:messages].each_index.reject { |index| sent[index] == request[:messages][index] }
  end

  describe ".of" do
    it "ignores top-level params other than system and tools" do
      expect(digest.of(params.merge(model: "claude-y", max_tokens: 1, thinking: { type: "disabled" }))).
        must_equal digest.of(params)
    end
  end

  describe ".omit_stale_thinking" do
    it "keeps every thinking block when nothing changed" do
      expect(stale_indexes(params)).must_be_empty
    end

    it "ignores cache_control and key order" do
      cached = [*messages[0...-1],
                { content: [{ type: "text", text: "Thanks, that's all.", cache_control: { type: "ephemeral" } }],
                  role: "user", },]

      expect(stale_indexes(params(messages: cached, tools: tools.map { |t| t.to_a.reverse.to_h }))).must_be_empty
    end

    it "ignores a change to a deferred tool nothing references" do
      expect(stale_indexes(params(tools: reword(tools, "unused_tool", "Changed.")))).must_be_empty
    end

    it "leaves out every thinking block when a tool changes" do
      expect(stale_indexes(params(tools: reword(tools, "get_weather", "Reworded.")))).must_equal [1, 3, 5, 7, 9]
    end

    it "leaves out every thinking block when the system prompt changes" do
      expect(stale_indexes(params(system: [{ type: "text", text: "You are terse." }]))).must_equal [1, 3, 5, 7, 9]
    end

    it "leaves out the thinking after a changed tool result and keeps the thinking before it" do
      changed = messages.dup
      changed[weather_result_index] = tool_result("toolu_1", "Rain, 9C")

      expect(stale_indexes(params(messages: changed))).must_equal [3, 5, 7, 9]
    end

    it "leaves out the thinking after a reference to a deferred tool whose definition changed" do
      expect(stale_indexes(params(tools: reword(tools, "list_events", "Reworded.")))).must_equal [7, 9]
    end

    it "leaves out the thinking after a load whose reference is dropped" do
      lost = messages.dup
      lost[load_index] = tool_result("toolu_2", "")

      expect(stale_indexes(params(messages: lost, tools: tools.reject { |t| t[:name] == "list_events" }))).
        must_equal [7, 9]
    end

    it "leaves out every thinking block of a stale message and keeps its other blocks" do
      changed = params(system: [{ type: "text", text: "You are terse." }])
      sent, omitted = digest.omit_stale_thinking(changed, recorded)

      expect(sent[1]).must_equal({ role: "assistant", content: [tool_use("toolu_1", "get_weather")] })
      expect(omitted).must_equal 5
    end

    it "keeps thinking produced after riffer started leaving earlier thinking out" do
      changed = messages.dup
      changed[weather_result_index] = tool_result("toolu_1", "Rain, 9C")
      sent, = digest.omit_stale_thinking(params(messages: changed), recorded)
      later = { role: "assistant", content: [thinking("sig-6"), { type: "text", text: "You're welcome." }] }
      history = [*changed, later, { role: "user", content: "Bye." }]
      recorded_later = recorded.merge(changed.size => [digest.of(params(messages: sent))])

      expect(stale_indexes(params(messages: history), recorded_later)).must_equal [3, 5, 7, 9]
    end

    it "keeps thinking with no recorded digest" do
      expect(stale_indexes(params(tools: reword(tools, "get_weather", "Reworded.")), {})).must_be_empty
    end
  end
end
