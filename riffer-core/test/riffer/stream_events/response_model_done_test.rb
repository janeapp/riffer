# frozen_string_literal: true

require "test_helper"

describe Riffer::StreamEvents::ResponseModelDone do
  describe "#initialize" do
    it "sets the model" do
      event = Riffer::StreamEvents::ResponseModelDone.new(model: "claude-haiku-5-5-20261001")

      expect(event.model).must_equal "claude-haiku-5-5-20261001"
    end

    it "sets default role to assistant" do
      event = Riffer::StreamEvents::ResponseModelDone.new(model: "claude-haiku-5-5-20261001")

      expect(event.role).must_equal :assistant
    end
  end

  describe "#to_h" do
    it "returns hash with role and model" do
      event = Riffer::StreamEvents::ResponseModelDone.new(model: "gpt-5.5-2026-09-01")

      expect(event.to_h).must_equal({ role: :assistant, model: "gpt-5.5-2026-09-01" })
    end
  end
end
