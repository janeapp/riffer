# frozen_string_literal: true

require "test_helper"

describe Riffer::Tracing::StreamRecorder do
  describe "#time_to_first_chunk" do
    def build_recorder(clock_values)
      remaining = clock_values.dup
      Riffer::Tracing::StreamRecorder.new([], clock: -> { remaining.shift })
    end

    it "measures from construction to the first event" do
      recorder = build_recorder([1.0, 1.5])
      recorder << Riffer::StreamEvents::TextDelta.new("Hi")

      expect(recorder.time_to_first_chunk).must_equal 0.5
    end

    it "counts a non-text event as the first chunk" do
      recorder = build_recorder([1.0, 1.25])
      recorder << Riffer::StreamEvents::ToolCallDelta.new(item_id: "call_1", name: "my_tool", arguments_delta: "{}")

      expect(recorder.time_to_first_chunk).must_equal 0.25
    end

    it "does not count provider metadata as the first chunk" do
      now = 1.0
      recorder = Riffer::Tracing::StreamRecorder.new([], clock: -> { now })
      now = 1.25
      recorder << Riffer::StreamEvents::ProviderMetadataDone.new(provider_metadata: { "upstream" => "a" })
      now = 1.5
      recorder << Riffer::StreamEvents::TextDelta.new("Hi")

      expect(recorder.time_to_first_chunk).must_equal 0.5
    end

    it "keeps the first measurement across subsequent events" do
      recorder = build_recorder([1.0, 1.5, 9.0])
      recorder << Riffer::StreamEvents::TextDelta.new("Hi")
      recorder << Riffer::StreamEvents::TextDone.new("Hi")

      expect(recorder.time_to_first_chunk).must_equal 0.5
    end

    it "is nil when no event arrives" do
      recorder = build_recorder([1.0])

      expect(recorder.time_to_first_chunk).must_be_nil
    end
  end

  describe "#model" do
    it "records the model from FinishReasonDone" do
      recorder = Riffer::Tracing::StreamRecorder.new([])
      recorder << Riffer::StreamEvents::FinishReasonDone.new(finish_reason: :stop, model: "gpt-5.4-mini-2026-03-17")

      expect(recorder.model).must_equal "gpt-5.4-mini-2026-03-17"
    end
  end
end
