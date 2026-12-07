# frozen_string_literal: true

require "test_helper"

describe Riffer::StreamEvents::ModelDone do
  describe "#initialize" do
    it "sets the model" do
      event = Riffer::StreamEvents::ModelDone.new(model: "gpt-5.4-mini-2026-03-17")

      expect(event.model).must_equal "gpt-5.4-mini-2026-03-17"
    end

    it "sets default role to assistant" do
      event = Riffer::StreamEvents::ModelDone.new(model: "gpt-5.4-mini-2026-03-17")

      expect(event.role).must_equal :assistant
    end
  end

  describe "#to_h" do
    it "returns hash with role and model" do
      event = Riffer::StreamEvents::ModelDone.new(model: "gpt-5.4-mini-2026-03-17")

      expect(event.to_h).must_equal({ role: :assistant, model: "gpt-5.4-mini-2026-03-17" })
    end
  end
end
