# frozen_string_literal: true

require "test_helper"

describe Riffer::StreamEvents::ToolExecutionDone do
  let(:event) do
    Riffer::StreamEvents::ToolExecutionDone.new(
      call_id: "call_123",
      name: "weather_lookup",
      arguments: '{"city":"Toronto"}',
      content: "Unknown city",
      error: "Unknown city",
      error_type: :execution_error,
      duration: 0.25,
      token_usage: Riffer::Providers::TokenUsage.new(input_tokens: 100, output_tokens: 50),
    )
  end

  it "defaults the role to tool" do
    expect(event.role).must_equal :tool
  end

  describe "#to_h" do
    it "returns hash with all fields" do
      expect(event.to_h).must_equal(
        {
          role: :tool,
          call_id: "call_123",
          name: "weather_lookup",
          arguments: '{"city":"Toronto"}',
          content: "Unknown city",
          error: "Unknown city",
          error_type: :execution_error,
          duration: 0.25,
          token_usage: { input_tokens: 100, output_tokens: 50 },
        },
      )
    end
  end
end
