# frozen_string_literal: true

require "test_helper"

describe Riffer::StreamEvents::ToolExecutionStart do
  let(:event) do
    Riffer::StreamEvents::ToolExecutionStart.new(call_id: "call_123", name: "weather_lookup",
                                                 arguments: '{"city":"Toronto"}',)
  end

  it "defaults the role to tool" do
    expect(event.role).must_equal :tool
  end

  describe "#to_h" do
    it "returns hash with all fields" do
      expect(event.to_h).must_equal(
        { role: :tool, call_id: "call_123", name: "weather_lookup", arguments: '{"city":"Toronto"}' },
      )
    end
  end
end
