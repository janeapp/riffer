# frozen_string_literal: true

require "test_helper"

describe Riffer::Wire do
  let(:tool) do
    Class.new(Riffer::Tool) do
      identifier "files/read"
      description "Reads a file"
    end
  end

  describe ".encode_tool_name" do
    it "replaces slashes with the separator" do
      expect(Riffer::Wire.encode_tool_name("files/read")).must_equal "files__read"
    end
  end

  describe ".decode_tool_name" do
    it "returns the name of the tool whose encoded name matches" do
      expect(Riffer::Wire.decode_tool_name("files__read", tools: [tool])).must_equal "files/read"
    end

    it "returns the wire name when no tool matches" do
      expect(Riffer::Wire.decode_tool_name("unknown__tool", tools: [tool])).must_equal "unknown__tool"
    end
  end
end
