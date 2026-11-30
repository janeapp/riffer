# frozen_string_literal: true

require "test_helper"

describe Riffer::Messages::Tool::LoadedTool do
  describe ".from_tool" do
    it "snapshots the tool's name, description and parameters schema" do
      tool = stub_tool("ListEvents") do
        description "Lists calendar events"
        params { required :date, :string }
      end

      loaded_tool = Riffer::Messages::Tool::LoadedTool.from_tool(tool)

      expect(loaded_tool.to_h).must_equal(
        { name: "list_events", description: "Lists calendar events", parameters: tool.parameters_schema },
      )
    end
  end

  describe ".from_hash" do
    it "round-trips every attribute" do
      loaded_tool = Riffer::Messages::Tool::LoadedTool.new(
        name: "list_events",
        description: "Lists calendar events",
        parameters: { type: "object", properties: { date: { type: "string" } }, required: ["date"] },
      )

      assert_round_trips loaded_tool
    end

    it "raises when the hash is missing the name or parameters" do
      [{ parameters: {} }, { name: "list_events" }].each do |hash|
        error = expect { Riffer::Messages::Tool::LoadedTool.from_hash(hash) }.must_raise(Riffer::ArgumentError)

        expect(error.message).must_equal "Loaded tool hash must include :name and :parameters"
      end
    end
  end
end
