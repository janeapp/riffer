# frozen_string_literal: true

require "test_helper"

describe Riffer::Agent::Session do
  let(:user) { Riffer::Messages::User.new("hi", id: "u_1") }
  let(:plain_assistant) { Riffer::Messages::Assistant.new("hello", id: "a_1") }
  let(:tc) { Riffer::Messages::Assistant::ToolCall.new(call_id: "c_1", name: "weather", arguments: "{}") }
  let(:tool_assistant) { Riffer::Messages::Assistant.new("", id: "a_2", tool_calls: [tc]) }
  let(:tool_msg) { Riffer::Messages::Tool.new("sunny", id: "t_1", tool_call_id: "c_1", name: "weather") }

  let(:session) do
    Riffer::Agent::Session.new(messages: [user, plain_assistant, tool_assistant, tool_msg])
  end

  describe "#initialize" do
    it "defaults to an empty messages array" do
      expect(Riffer::Agent::Session.new.messages).must_equal []
    end

    it "accepts a seeded messages array" do
      expect(Riffer::Agent::Session.new(messages: [user]).messages).must_equal [user]
    end

    it "copies the messages array it is given" do
      seed = [user]
      Riffer::Agent::Session.new(messages: seed).add(plain_assistant)

      expect(seed).must_equal [user]
    end

    it "defaults token_usage to nil" do
      expect(Riffer::Agent::Session.new.token_usage).must_be_nil
    end

    it "accepts a seeded token_usage" do
      usage = Riffer::Providers::TokenUsage.new(input_tokens: 10, output_tokens: 5)

      expect(Riffer::Agent::Session.new(token_usage: usage).token_usage).must_be_same_as usage
    end

    it "raises on a non-TokenUsage token_usage" do
      expect { Riffer::Agent::Session.new(token_usage: { input_tokens: 1 }) }.must_raise Riffer::ArgumentError
    end
  end

  describe "#token_usage=" do
    it "raises on a non-TokenUsage, non-nil value" do
      error = expect { Riffer::Agent::Session.new.token_usage = 42 }.must_raise Riffer::ArgumentError
      expect(error.message).must_match(/token_usage must be a Riffer::Providers::TokenUsage or nil, got Integer/)
    end
  end

  describe "serialization" do
    let(:usage) do
      Riffer::Providers::TokenUsage.new(input_tokens: 812, output_tokens: 40, cache_read_tokens: 100, cost: 0.25)
    end
    let(:system) { Riffer::Messages::System.new("Be brief.", id: "s_1") }
    let(:saved) do
      Riffer::Agent::Session.new(messages: [system, user, tool_assistant, tool_msg, plain_assistant],
                                 token_usage: usage,)
    end

    it "writes the schema version, messages and token usage" do
      expect(saved.to_h).must_equal(
        schema_version: 1,
        messages: [system, user, tool_assistant, tool_msg, plain_assistant].map(&:to_h),
        token_usage: { input_tokens: 812, output_tokens: 40, cache_read_tokens: 100, cost: 0.25 },
      )
    end

    it "writes a nil token usage when nothing has been reported" do
      expect(Riffer::Agent::Session.new(messages: [user]).to_h[:token_usage]).must_be_nil
    end

    it "round-trips through to_h and from_h" do
      loaded = Riffer::Agent::Session.from_h(saved.to_h)

      expect([loaded.messages.map(&:to_h), loaded.token_usage.to_h]).must_equal [saved.to_h[:messages], usage.to_h]
    end

    it "round-trips through to_json and from_json" do
      loaded = Riffer::Agent::Session.from_json(saved.to_json)

      expect(loaded.to_h).must_equal saved.to_h
    end

    it "serializes through JSON.generate" do
      expect(JSON.generate(saved)).must_equal saved.to_json
    end

    it "loads a session with no token usage" do
      loaded = Riffer::Agent::Session.from_h(Riffer::Agent::Session.new(messages: [user]).to_h)

      expect([loaded.messages.map(&:id), loaded.token_usage]).must_equal [["u_1"], nil]
    end

    it "keeps pending tool calls without repairing them" do
      loaded = Riffer::Agent::Session.from_json(Riffer::Agent::Session.new(messages: [user, tool_assistant]).to_json)

      expect(loaded.pending_tool_calls.last.map(&:call_id)).must_equal ["c_1"]
    end

    it "raises VersionError on an unsupported schema_version" do
      error = expect { Riffer::Agent::Session.from_h(saved.to_h.merge(schema_version: 2)) }.
        must_raise Riffer::Agent::Serializer::VersionError
      expect(error.message).must_match(/Unsupported session schema_version: 2/)
    end

    it "raises VersionError when schema_version is missing" do
      expect { Riffer::Agent::Session.from_h({ messages: [] }) }.must_raise Riffer::Agent::Serializer::VersionError
    end
  end

  describe "save and resume with an agent" do
    let(:calls) { [] }
    let(:tool_class) do
      seen = calls
      stub_tool("SessionResumeTool") do
        description "Records each call"
        define_method(:call) do |context:|
          seen << :called
          text("done")
        end
      end
    end
    let(:agent_class) do
      tool = tool_class
      stub_agent("SessionResumeAgent") do
        model "mock/riffer-1"
        instructions "Be brief."
        uses_tools [tool]
      end
    end

    it "restores the token usage and runs pending tool calls once" do
      original = agent_class.new
      original.provider.stub_response(
        "",
        tool_calls: [{ name: "session_resume_tool", arguments: "{}" }],
        token_usage: Riffer::Providers::TokenUsage.new(input_tokens: 100, output_tokens: 10),
      )
      original.session.on_message { |message| original.interrupt! if message.is_a?(Riffer::Messages::Assistant) }
      original.generate("Use the tool")

      row = { agent: original.to_json, session: original.session.to_json }
      resumed = Riffer::Agent.from_json(
        row[:agent],
        session: Riffer::Agent::Session.from_json(row[:session]),
        tool_resolver: ->(_descriptor) { tool_class },
      )
      restored_usage = resumed.context.token_usage.to_h
      resumed.provider.stub_response(
        "All done",
        token_usage: Riffer::Providers::TokenUsage.new(input_tokens: 50, output_tokens: 5),
      )
      response = resumed.generate

      expect([restored_usage, calls, response.content, resumed.context.token_usage.to_h]).must_equal [
        { input_tokens: 100, output_tokens: 10 },
        [:called],
        "All done",
        { input_tokens: 150, output_tokens: 15 },
      ]
    end
  end

  describe "#on_message" do
    it "raises Riffer::ArgumentError when no block is given" do
      error = expect { Riffer::Agent::Session.new.on_message }.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/on_message requires a block/)
    end

    it "returns self for chaining" do
      s = Riffer::Agent::Session.new

      expect(s.on_message { |_| }).must_be_same_as s
    end

    it "fires every registered callback in order on #add" do
      calls = []
      s = Riffer::Agent::Session.new
      s.on_message { |m| calls << [1, m] }
      s.on_message { |m| calls << [2, m] }
      s.add(user)

      expect(calls).must_equal [[1, user], [2, user]]
    end

    it "does not fire callbacks on #set" do
      fired = []
      s = Riffer::Agent::Session.new
      s.on_message { |m| fired << m }
      s.set([user, plain_assistant])

      expect(fired).must_equal []
    end

    it "does not fire callbacks on #unset" do
      fired = []
      s = Riffer::Agent::Session.new(messages: [plain_assistant])
      s.on_message { |m| fired << m }
      s.unset

      expect(fired).must_equal []
    end

    it "preserves registered callbacks across #set" do
      fired = []
      s = Riffer::Agent::Session.new
      s.on_message { |m| fired << m }
      s.set([user])
      s.add(plain_assistant)

      expect(fired).must_equal [plain_assistant]
    end

    it "does not fire callbacks on #update" do
      fired = []
      s = Riffer::Agent::Session.new(messages: [plain_assistant])
      s.on_message { |m| fired << m }
      s.update(id: "a_1", content: "new")

      expect(fired).must_equal []
    end

    it "does not fire callbacks on #remove" do
      fired = []
      s = Riffer::Agent::Session.new(messages: [plain_assistant])
      s.on_message { |m| fired << m }
      s.remove(id: "a_1")

      expect(fired).must_equal []
    end

    it "does not fire callbacks on #add when silent: true" do
      fired = []
      s = Riffer::Agent::Session.new
      s.on_message { |m| fired << m }
      s.add(user, silent: true)

      expect(fired).must_equal []
    end
  end

  describe "#add" do
    it "appends the message to #messages" do
      s = Riffer::Agent::Session.new
      s.add(user)

      expect(s.messages).must_equal [user]
    end

    it "returns the appended message" do
      s = Riffer::Agent::Session.new

      expect(s.add(user)).must_be_same_as user
    end

    it "still appends to #messages when silent: true" do
      s = Riffer::Agent::Session.new
      s.add(user, silent: true)

      expect(s.messages).must_equal [user]
    end

    it "places a tool result after its parent's tool results, ahead of later messages" do
      second_call = Riffer::Messages::Assistant::ToolCall.new(call_id: "c_2", name: "weather", arguments: "{}")
      parent = Riffer::Messages::Assistant.new("", id: "a_3", tool_calls: [tc, second_call])
      follow_up = Riffer::Messages::User.new("next", id: "u_2")
      second = Riffer::Messages::Tool.new("rainy", id: "t_2", tool_call_id: "c_2", name: "weather")
      s = Riffer::Agent::Session.new(messages: [user, parent, tool_msg, follow_up])
      s.add(second)

      expect(s.messages).must_equal [user, parent, tool_msg, second, follow_up]
    end

    it "appends a tool result whose parent is not in history" do
      s = Riffer::Agent::Session.new(messages: [user])
      s.add(tool_msg)

      expect(s.messages).must_equal [user, tool_msg]
    end
  end

  describe "#set" do
    it "replaces the messages array with the given array" do
      s = Riffer::Agent::Session.new(messages: [user])
      s.set([plain_assistant])

      expect(s.messages).must_equal [plain_assistant]
    end

    it "returns self for chaining" do
      s = Riffer::Agent::Session.new

      expect(s.set([user])).must_be_same_as s
    end
  end

  describe "#unset" do
    it "clears the session" do
      s = Riffer::Agent::Session.new(messages: [user, plain_assistant])
      s.unset

      expect(s.messages).must_equal []
    end

    it "returns self for chaining" do
      s = Riffer::Agent::Session.new(messages: [user])

      expect(s.unset).must_be_same_as s
    end
  end

  describe "#remove" do
    it "removes a plain assistant message and returns it" do
      result = session.remove(id: "a_1")

      expect(result).must_equal plain_assistant
      expect(session.find { |m| m.id == "a_1" }).must_be_nil
    end

    it "cascades to Tool children when the target carries tool_calls" do
      session.remove(id: "a_2")

      expect(session.find { |m| m.id == "a_2" }).must_be_nil
      expect(session.find { |m| m.is_a?(Riffer::Messages::Tool) && m.tool_call_id == "c_1" }).must_be_nil
    end

    it "removes user and system messages" do
      sys_msg = Riffer::Messages::System.new("hi", id: "s_1")
      s = Riffer::Agent::Session.new(messages: [sys_msg, user])
      s.remove(id: "u_1")

      expect(s.find { |m| m.id == "u_1" }).must_be_nil
      s.remove(id: "s_1")

      expect(s.find { |m| m.id == "s_1" }).must_be_nil
    end

    it "raises Riffer::ArgumentError when called on a Tool message" do
      expect { session.remove(id: "t_1") }.must_raise Riffer::ArgumentError
    end

    it "returns nil when no message matches" do
      expect(session.remove(id: "missing")).must_be_nil
    end
  end

  describe "#update with id:" do
    it "replaces content preserving id, tool_calls, token_usage on assistant" do
      usage = Riffer::Providers::TokenUsage.new(input_tokens: 1, output_tokens: 2)
      a = Riffer::Messages::Assistant.new("old", id: "a_x", tool_calls: [tc], token_usage: usage)
      s = Riffer::Agent::Session.new(messages: [a])
      result = s.update(id: "a_x", content: "new")

      expect(result.content).must_equal "new"
      expect(result.id).must_equal "a_x"
      expect(result.tool_calls).must_equal [tc]
      expect(result.token_usage).must_be_same_as usage
    end

    it "preserves reasoning on assistant" do
      part = Riffer::Messages::Assistant::ReasoningPart.new(type: :text, text: "Thinking", format: "mock-v1")
      a = Riffer::Messages::Assistant.new("old", id: "a_x", reasoning: [part])
      s = Riffer::Agent::Session.new(messages: [a])
      result = s.update(id: "a_x", content: "new")

      expect(result.reasoning).must_equal [part]
    end

    it "strips reasoning from an assistant when given an empty array" do
      part = Riffer::Messages::Assistant::ReasoningPart.new(type: :text, text: "Thinking", format: "mock-v1")
      a = Riffer::Messages::Assistant.new("old", id: "a_x", reasoning: [part])
      s = Riffer::Agent::Session.new(messages: [a])
      result = s.update(id: "a_x", reasoning: [])

      expect(result.reasoning).must_equal []
      expect(result.content).must_equal "old"
    end

    it "preserves finish_reason and finish_reason_raw on assistant" do
      a = Riffer::Messages::Assistant.new("old", id: "a_x", finish_reason: :length, finish_reason_raw: "max_tokens")
      s = Riffer::Agent::Session.new(messages: [a])
      result = s.update(id: "a_x", content: "new")

      expect([result.finish_reason, result.finish_reason_raw]).must_equal [:length, "max_tokens"]
    end

    it "preserves provider_metadata on assistant" do
      a = Riffer::Messages::Assistant.new("old", id: "a_x", provider_metadata: { "upstream" => "us-east-1" })
      s = Riffer::Agent::Session.new(messages: [a])
      result = s.update(id: "a_x", content: "new")

      expect(result.provider_metadata).must_equal({ "upstream" => "us-east-1" })
    end

    it "replaces provider_metadata on assistant when given" do
      a = Riffer::Messages::Assistant.new("old", id: "a_x", provider_metadata: { "upstream" => "us-east-1" })
      s = Riffer::Agent::Session.new(messages: [a])
      result = s.update(id: "a_x", provider_metadata: { "upstream" => "eu-west-1" })

      expect(result.provider_metadata).must_equal({ "upstream" => "eu-west-1" })
    end

    it "preserves the model on assistant" do
      a = Riffer::Messages::Assistant.new("old", id: "a_x", model: "gpt-5.4-mini-2026-03-17")
      s = Riffer::Agent::Session.new(messages: [a])
      result = s.update(id: "a_x", content: "new")

      expect(result.model).must_equal "gpt-5.4-mini-2026-03-17"
    end

    it "preserves files on a user message" do
      file = Riffer::Messages::User::FilePart.new(media_type: "text/plain", data: "x")
      u = Riffer::Messages::User.new("old", id: "u_x", files: [file])
      s = Riffer::Agent::Session.new(messages: [u])
      result = s.update(id: "u_x", content: "new")

      expect(result.content).must_equal "new"
      expect(result.files).must_equal [file]
    end

    it "updates a system message in place" do
      sys = Riffer::Messages::System.new("old", id: "s_x")
      s = Riffer::Agent::Session.new(messages: [sys])
      result = s.update(id: "s_x", content: "new")

      expect(result.content).must_equal "new"
      expect(result.id).must_equal "s_x"
    end

    it "raises Riffer::ArgumentError on unknown id" do
      expect { session.update(id: "missing", content: "x") }.must_raise Riffer::ArgumentError
    end

    it "raises Riffer::ArgumentError when both id: and tool_call_id: are given" do
      expect { session.update(id: "a_1", tool_call_id: "c_1", content: "x") }.must_raise Riffer::ArgumentError
    end

    it "raises Riffer::ArgumentError when neither id: nor tool_call_id: is given" do
      expect { session.update(content: "x") }.must_raise Riffer::ArgumentError
    end

    it "cascades to Tool children when tool_calls is cleared" do
      session.update(id: "a_2", tool_calls: [])

      expect(session.find { |m| m.is_a?(Riffer::Messages::Tool) && m.tool_call_id == "c_1" }).must_be_nil
    end

    it "cascades to Tool children only for dropped call_ids" do
      tc_a = Riffer::Messages::Assistant::ToolCall.new(call_id: "c_a", name: "t", arguments: "{}")
      tc_b = Riffer::Messages::Assistant::ToolCall.new(call_id: "c_b", name: "t", arguments: "{}")
      asst = Riffer::Messages::Assistant.new("", id: "a_x", tool_calls: [tc_a, tc_b])
      tool_a = Riffer::Messages::Tool.new("a", id: "t_a", tool_call_id: "c_a", name: "t")
      tool_b = Riffer::Messages::Tool.new("b", id: "t_b", tool_call_id: "c_b", name: "t")
      s = Riffer::Agent::Session.new(messages: [asst, tool_a, tool_b])
      s.update(id: "a_x", tool_calls: [tc_a])

      expect(s.find { |m| m.is_a?(Riffer::Messages::Tool) && m.tool_call_id == "c_a" }).must_equal tool_a
      expect(s.find { |m| m.is_a?(Riffer::Messages::Tool) && m.tool_call_id == "c_b" }).must_be_nil
    end
  end

  describe "#update on an assistant with parts" do
    let(:search) { Riffer::Messages::Assistant::ServerToolPart.new(name: "web_search", kind: :call, data: "{}") }
    let(:reasoning) { Riffer::Messages::Assistant::ReasoningPart.new(type: :text, text: "Thinking", format: "mock-v1") }
    let(:assistant) do
      Riffer::Messages::Assistant.new(
        id: "a_x",
        parts: [Riffer::Messages::Assistant::TextPart.new("Let me check."), search, reasoning],
      )
    end
    let(:s) { Riffer::Agent::Session.new(messages: [assistant]) }

    it "keeps the parts when the update doesn't touch content, tool_calls or reasoning" do
      result = s.update(id: "a_x", finish_reason: :stop)

      expect(result.parts).must_equal assistant.parts
      expect(result.finish_reason).must_equal :stop
    end

    it "replaces the parts as given" do
      parts = [search, Riffer::Messages::Assistant::TextPart.new("Redacted.")]
      result = s.update(id: "a_x", parts: parts)

      expect(result.parts).must_equal parts
    end

    it "rebuilds the parts in the default order on a content edit, dropping server tool parts" do
      result = s.update(id: "a_x", content: "Redacted.")

      expect(result.parts).must_equal [reasoning, Riffer::Messages::Assistant::TextPart.new("Redacted.")]
    end

    it "raises Riffer::ArgumentError when parts: comes with content:" do
      expect { s.update(id: "a_x", parts: [search], content: "x") }.must_raise Riffer::ArgumentError
    end
  end

  describe "#update with tool_call_id:" do
    let(:snapshot) do
      Riffer::Messages::Tool::LoadedTool.new(name: "weather", description: "Gets the weather", parameters: {})
    end

    it "replaces tool result content preserving name and id" do
      result = session.update(tool_call_id: "c_1", content: "rainy")

      expect(result.content).must_equal "rainy"
      expect(result.tool_call_id).must_equal "c_1"
      expect(result.name).must_equal "weather"
      expect(result.id).must_equal "t_1"
    end

    it "plumbs error and error_type" do
      result = session.update(tool_call_id: "c_1", content: "boom", error: "failed", error_type: :execution_error)

      expect(result.error).must_equal "failed"
      expect(result.error_type).must_equal :execution_error
      expect(result.error?).must_equal true
    end

    it "keeps loaded_tools when another attribute changes" do
      loading = Riffer::Messages::Tool.new("", id: "t_1", tool_call_id: "c_1", name: "find", loaded_tools: [snapshot])
      session = Riffer::Agent::Session.new(messages: [user, tool_assistant, loading])

      expect(session.update(tool_call_id: "c_1", content: "").loaded_tools).must_equal [snapshot]
    end

    it "replaces loaded_tools when given" do
      result = session.update(tool_call_id: "c_1", loaded_tools: [snapshot])

      expect(result.loaded_tools).must_equal [snapshot]
    end

    it "raises Riffer::ArgumentError on unknown tool_call_id" do
      expect { session.update(tool_call_id: "missing", content: "x") }.must_raise Riffer::ArgumentError
    end
  end

  describe "#orphaned_tool_call_ids" do
    it "returns [] when every tool_call has a matching tool result" do
      expect(session.orphaned_tool_call_ids).must_equal []
    end

    it "returns the unmatched call_ids" do
      tc1 = Riffer::Messages::Assistant::ToolCall.new(call_id: "c_a", name: "t", arguments: "{}")
      tc2 = Riffer::Messages::Assistant::ToolCall.new(call_id: "c_b", name: "t", arguments: "{}")
      asst = Riffer::Messages::Assistant.new("", id: "a_x", tool_calls: [tc1, tc2])
      result = Riffer::Messages::Tool.new("ok", id: "t_x", tool_call_id: "c_a", name: "t")
      s = Riffer::Agent::Session.new(messages: [asst, result])

      expect(s.orphaned_tool_call_ids).must_equal ["c_b"]
    end

    it "returns [] for an empty session" do
      expect(Riffer::Agent::Session.new.orphaned_tool_call_ids).must_equal []
    end
  end

  describe "#pending_tool_calls" do
    it "returns [nil, []] for an empty session" do
      expect(Riffer::Agent::Session.new.pending_tool_calls).must_equal [nil, []]
    end

    it "returns [assistant, []] when the last assistant has no tool_calls" do
      s = Riffer::Agent::Session.new(messages: [plain_assistant])
      assistant, pending = s.pending_tool_calls

      expect(assistant).must_equal plain_assistant
      expect(pending).must_equal []
    end

    it "returns [assistant, []] when every tool_call has a matching result" do
      assistant, pending = session.pending_tool_calls

      expect(assistant).must_equal tool_assistant
      expect(pending).must_equal []
    end

    it "returns [assistant, pending] when some calls are unanswered" do
      tc1 = Riffer::Messages::Assistant::ToolCall.new(call_id: "c_a", name: "t", arguments: "{}")
      tc2 = Riffer::Messages::Assistant::ToolCall.new(call_id: "c_b", name: "t", arguments: "{}")
      asst = Riffer::Messages::Assistant.new("", id: "a_x", tool_calls: [tc1, tc2])
      result = Riffer::Messages::Tool.new("ok", id: "t_x", tool_call_id: "c_a", name: "t")
      s = Riffer::Agent::Session.new(messages: [asst, result])
      assistant, pending = s.pending_tool_calls

      expect(assistant).must_equal asst
      expect(pending.map(&:call_id)).must_equal ["c_b"]
    end
  end

  describe "#discard_pending_tool_calls" do
    let(:tc_b) { Riffer::Messages::Assistant::ToolCall.new(call_id: "c_b", name: "weather", arguments: "{}") }
    let(:pending_assistant) { Riffer::Messages::Assistant.new("", id: "a_3", tool_calls: [tc, tc_b]) }

    it "returns the filled call ids" do
      s = Riffer::Agent::Session.new(messages: [user, pending_assistant])

      expect(s.discard_pending_tool_calls).must_equal %w[c_1 c_b]
    end

    it "appends :interrupted placeholder results after the parent assistant" do
      s = Riffer::Agent::Session.new(messages: [user, pending_assistant])
      s.discard_pending_tool_calls
      placeholders = s.messages.drop(2) #: Array[Riffer::Messages::Tool]

      expect(placeholders.map(&:tool_call_id)).must_equal %w[c_1 c_b]
      expect(placeholders.map(&:error_type)).must_equal %i[interrupted interrupted]
      expect(placeholders.first.content).must_equal "Tool call interrupted before completion."
      expect(s.pending_tool_calls.last).must_equal []
    end

    it "only fills calls that have no result yet" do
      done = Riffer::Messages::Tool.new("sunny", id: "t_2", tool_call_id: "c_1", name: "weather")
      s = Riffer::Agent::Session.new(messages: [user, pending_assistant, done])

      expect(s.discard_pending_tool_calls).must_equal ["c_b"]
      expect(s.orphaned_tool_call_ids).must_equal []
    end

    it "returns [] and leaves messages unchanged when nothing is pending" do
      original = session.messages.dup

      expect(session.discard_pending_tool_calls).must_equal []
      expect(session.messages).must_equal original
    end

    it "does not fire on_message for placeholders" do
      seen = []
      s = Riffer::Agent::Session.new(messages: [user, pending_assistant])
      s.on_message { |m| seen << m }
      s.discard_pending_tool_calls

      expect(seen).must_equal []
    end

    it "fills pending calls left by a run aborted outside riffer's interrupt handling" do
      tool = stub_tool("AbortedRunTool") do
        description "Never runs"
        def call(context:)
          text("done")
        end
      end
      agent_class = stub_agent("AbortedRunAgent") do
        model "mock/riffer-1"
        uses_tools [tool]
      end
      agent = agent_class.new
      agent.provider.stub_response("", tool_calls: [{ name: "aborted_run_tool", arguments: "{}" }])
      abort_error = Class.new(StandardError)
      agent.session.on_message do |msg|
        raise abort_error if msg.is_a?(Riffer::Messages::Assistant) && !msg.tool_calls.empty?
      end

      expect { agent.generate("Call tool") }.must_raise abort_error

      _, pending = agent.session.pending_tool_calls
      filled = agent.session.discard_pending_tool_calls

      expect(filled).must_equal pending.map(&:call_id)
      expect(filled.length).must_equal 1
      expect(agent.session.orphaned_tool_call_ids).must_equal []
    end
  end

  describe "Enumerable" do
    it "yields each message via #each" do
      collected = session.to_a

      expect(collected).must_equal [user, plain_assistant, tool_assistant, tool_msg]
    end

    it "supports #find" do
      expect(session.find { |m| m.id == "a_1" }).must_equal plain_assistant
    end

    it "supports #count with a block" do
      expect(session.count { |m| m.is_a?(Riffer::Messages::Assistant) }).must_equal 2
    end

    it "supports #reverse_each" do
      # TODO: Replace with rfind when minimum Ruby is 4.0+
      first_assistant_from_end = session.reverse_each.find { |m| m.is_a?(Riffer::Messages::Assistant) }

      expect(first_assistant_from_end).must_equal tool_assistant
    end

    it "returns an Enumerator when #each is called without a block" do
      expect(session.each).must_be_kind_of Enumerator
    end
  end

  describe "#steps" do
    it "is zero when there are no assistant messages" do
      s = Riffer::Agent::Session.new(messages: [user])

      expect(s.steps).must_equal 0
    end

    it "counts assistant messages only" do
      s = Riffer::Agent::Session.new(messages: [user, plain_assistant, tool_msg, tool_assistant])

      expect(s.steps).must_equal 2
    end
  end

  describe "#steps_since_last_user_message" do
    it "is zero when the last message is a user message" do
      s = Riffer::Agent::Session.new(messages: [user, plain_assistant, Riffer::Messages::User.new("again")])

      expect(s.steps_since_last_user_message).must_equal 0
    end

    it "counts only assistant messages after the last user message" do
      follow_up = Riffer::Messages::User.new("again")
      s = Riffer::Agent::Session.new(messages: [user, plain_assistant, follow_up, tool_assistant, tool_msg])

      expect(s.steps_since_last_user_message).must_equal 1
    end

    it "counts every assistant message when there is no user message" do
      s = Riffer::Agent::Session.new(messages: [plain_assistant, tool_assistant, tool_msg])

      expect(s.steps_since_last_user_message).must_equal 2
    end
  end

  describe "#final_assistant_message" do
    it "returns nil when there are no assistant messages" do
      s = Riffer::Agent::Session.new(messages: [user])

      expect(s.final_assistant_message).must_be_nil
    end

    it "returns the most recent assistant message" do
      s = Riffer::Agent::Session.new(messages: [user, plain_assistant, user, tool_assistant])

      expect(s.final_assistant_message).must_equal tool_assistant
    end

    it "ignores trailing non-assistant messages" do
      s = Riffer::Agent::Session.new(messages: [user, plain_assistant, tool_msg])

      expect(s.final_assistant_message).must_equal plain_assistant
    end
  end
end
