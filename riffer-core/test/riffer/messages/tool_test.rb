# frozen_string_literal: true

require "test_helper"

describe Riffer::Messages::Tool do
  describe "#role" do
    it "returns tool" do
      message = Riffer::Messages::Tool.new("Result", tool_call_id: "123", name: "my_tool")

      expect(message.role).must_equal :tool
    end
  end

  describe ".from_hash" do
    it "builds a Tool message with its id, tool_call_id, and name" do
      message = Riffer::Messages::Tool.from_hash(
        { role: "tool", content: "Result", id: "t-1", tool_call_id: "123", name: "my_tool" },
      )

      expect(message).must_be_instance_of Riffer::Messages::Tool
      expect(message.content).must_equal "Result"
      expect(message.id).must_equal "t-1"
      expect(message.tool_call_id).must_equal "123"
      expect(message.name).must_equal "my_tool"
    end

    it "returns a Tool message unchanged" do
      message = Riffer::Messages::Tool.new("Result", tool_call_id: "123", name: "my_tool")

      expect(Riffer::Messages::Tool.from_hash(message)).must_be_same_as message
    end

    it "defaults missing content to an empty string" do
      message = Riffer::Messages::Tool.from_hash({ role: "tool", tool_call_id: "123", name: "my_tool" })

      expect(message.content).must_equal ""
    end

    it "raises when the hash is missing the tool call id" do
      error = expect { Riffer::Messages::Tool.from_hash({ role: "tool", content: "Result", name: "my_tool" }) }.
        must_raise(Riffer::ArgumentError)

      expect(error.message).must_equal "Tool message hash must include :tool_call_id and :name"
    end

    it "raises when the hash is missing the name" do
      error = expect { Riffer::Messages::Tool.from_hash({ role: "tool", content: "Result", tool_call_id: "123" }) }.
        must_raise(Riffer::ArgumentError)

      expect(error.message).must_equal "Tool message hash must include :tool_call_id and :name"
    end

    it "round-trips an errored message through to_h" do
      message = Riffer::Messages::Tool.new(
        "Error: Unknown tool 'foo'",
        tool_call_id: "123",
        name: "foo",
        error: "Unknown tool 'foo'",
        error_type: :unknown_tool,
      )

      rebuilt = Riffer::Messages::Tool.from_hash(message.to_h)

      expect(rebuilt.error?).must_equal true
      expect(rebuilt.error).must_equal "Unknown tool 'foo'"
      expect(rebuilt.error_type).must_equal :unknown_tool
    end

    it "round-trips an errored message through a JSON round trip" do
      message = Riffer::Messages::Tool.new(
        "Error: Unknown tool 'foo'",
        tool_call_id: "123",
        name: "foo",
        error: "Unknown tool 'foo'",
        error_type: :unknown_tool,
      )

      json = JSON.parse(JSON.generate(message.to_h), symbolize_names: true)
      rebuilt = Riffer::Messages::Tool.from_hash(json)

      expect(rebuilt.error?).must_equal true
      expect(rebuilt.error).must_equal "Unknown tool 'foo'"
      expect(rebuilt.error_type).must_equal :unknown_tool
    end

    it "round-trips every attribute" do
      message = Riffer::Messages::Tool.new(
        "Error: Unknown tool 'foo'",
        id: "t-1",
        tool_call_id: "123",
        name: "foo",
        error: "Unknown tool 'foo'",
        error_type: :unknown_tool,
      )

      assert_round_trips message, omitted: %i[loaded_tools token_usage]
    end

    it "round-trips token_usage" do
      message = Riffer::Messages::Tool.new(
        "Summary",
        id: "t-1",
        tool_call_id: "123",
        name: "summarise",
        token_usage: Riffer::Providers::TokenUsage.new(input_tokens: 100, output_tokens: 50, cost: 0.42),
      )

      assert_round_trips message, omitted: %i[error error_type loaded_tools]
    end

    it "round-trips every attribute of a load" do
      message = Riffer::Messages::Tool.new(
        "",
        id: "t-1",
        tool_call_id: "123",
        name: "find_tools",
        loaded_tools: [
          Riffer::Messages::Tool::LoadedTool.new(
            name: "list_events",
            description: "Lists calendar events",
            parameters: { type: "object", properties: { date: { type: "string" } }, required: ["date"] },
          ),
          Riffer::Messages::Tool::LoadedTool.new(name: "create_event", description: nil, parameters: {}),
        ],
      )

      assert_round_trips message, omitted: %i[error error_type token_usage]
    end

    it "reads loaded_tools back as snapshots" do
      loaded_tool = Riffer::Messages::Tool::LoadedTool.new(name: "list_events", description: "Lists", parameters: {})
      message = Riffer::Messages::Tool.new("", tool_call_id: "123", name: "find_tools", loaded_tools: [loaded_tool])

      reloaded = Riffer::Messages::Tool.from_hash(JSON.parse(JSON.generate(message.to_h), symbolize_names: true))

      expect(reloaded.loaded_tools).must_equal [loaded_tool]
    end

    it "defaults loaded_tools to empty when the hash has none" do
      message = Riffer::Messages::Tool.from_hash({ role: "tool", content: "Result", tool_call_id: "123", name: "t" })

      expect(message.loaded_tools).must_equal []
    end
  end

  describe "#to_h" do
    it "returns hash with role, content, tool_call_id, and name" do
      message = Riffer::Messages::Tool.new("Result", tool_call_id: "123", name: "my_tool")
      expected = { role: :tool, content: "Result", tool_call_id: "123", name: "my_tool" }

      expect(message.to_h).must_equal expected
    end

    it "includes error and error_type when present" do
      message = Riffer::Messages::Tool.new(
        "Error: Unknown tool 'foo'",
        tool_call_id: "123",
        name: "foo",
        error: "Unknown tool 'foo'",
        error_type: :unknown_tool,
      )
      expected = {
        role: :tool,
        content: "Error: Unknown tool 'foo'",
        tool_call_id: "123",
        name: "foo",
        error: "Unknown tool 'foo'",
        error_type: :unknown_tool,
      }

      expect(message.to_h).must_equal expected
    end

    it "excludes error fields when not present" do
      message = Riffer::Messages::Tool.new("Success", tool_call_id: "123", name: "my_tool")

      expect(message.to_h.key?(:error)).must_equal false
      expect(message.to_h.key?(:error_type)).must_equal false
    end

    it "includes loaded_tools when the result loaded tools" do
      loaded_tool = Riffer::Messages::Tool::LoadedTool.new(name: "list_events", description: "Lists", parameters: {})
      message = Riffer::Messages::Tool.new("", tool_call_id: "123", name: "find_tools", loaded_tools: [loaded_tool])

      expect(message.to_h[:loaded_tools]).must_equal [{ name: "list_events", description: "Lists", parameters: {} }]
    end

    it "excludes loaded_tools when nothing was loaded" do
      message = Riffer::Messages::Tool.new("Success", tool_call_id: "123", name: "my_tool")

      expect(message.to_h.key?(:loaded_tools)).must_equal false
    end

    it "excludes token_usage when the tool reported none" do
      message = Riffer::Messages::Tool.new("Success", tool_call_id: "123", name: "my_tool")

      expect(message.to_h.key?(:token_usage)).must_equal false
    end
  end

  describe "#error?" do
    it "returns false when no error" do
      message = Riffer::Messages::Tool.new("Result", tool_call_id: "123", name: "my_tool")

      expect(message.error?).must_equal false
    end

    it "returns true when error is present" do
      message = Riffer::Messages::Tool.new(
        "Error: Something went wrong",
        tool_call_id: "123",
        name: "my_tool",
        error: "Something went wrong",
        error_type: :execution_error,
      )

      expect(message.error?).must_equal true
    end
  end

  describe "error attributes" do
    it "stores error message" do
      message = Riffer::Messages::Tool.new(
        "Error: Unknown tool",
        tool_call_id: "123",
        name: "foo",
        error: "Unknown tool 'foo'",
        error_type: :unknown_tool,
      )

      expect(message.error).must_equal "Unknown tool 'foo'"
    end

    it "stores error type" do
      message = Riffer::Messages::Tool.new(
        "Validation error: city is required",
        tool_call_id: "123",
        name: "weather",
        error: "city is required",
        error_type: :validation_error,
      )

      expect(message.error_type).must_equal :validation_error
    end
  end
end
