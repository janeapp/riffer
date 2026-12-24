# frozen_string_literal: true

require "test_helper"

IdentifierTestEvaluator = evaluator_subclass { judge_model JUDGE_MODEL }

describe Riffer::Evals::Evaluator do
  let(:evaluator_class) do
    evaluator_subclass do
      instructions "Test evaluation instructions"
      higher_is_better true
    end
  end

  let(:lower_is_better_class) do
    evaluator_subclass do
      instructions "Detects toxicity"
      higher_is_better false
    end
  end

  describe ".instructions" do
    it "returns the set instructions" do
      expect(evaluator_class.instructions).must_equal "Test evaluation instructions"
    end

    it "returns nil when not set" do
      anon_class = evaluator_subclass

      expect(anon_class.instructions).must_be_nil
    end
  end

  describe ".higher_is_better" do
    it "returns true when set to true" do
      expect(evaluator_class.higher_is_better).must_equal true
    end

    it "returns false when set to false" do
      expect(lower_is_better_class.higher_is_better).must_equal false
    end

    it "defaults to true when not set" do
      anon_class = evaluator_subclass

      expect(anon_class.higher_is_better).must_equal true
    end
  end

  describe ".judge_model" do
    it "returns the set judge model" do
      klass = evaluator_subclass do
        judge_model "anthropic/claude-sonnet-4-20250514"
      end

      expect(klass.judge_model).must_equal "anthropic/claude-sonnet-4-20250514"
    end

    it "returns nil when not set" do
      expect(evaluator_class.judge_model).must_be_nil
    end
  end

  describe ".judge_provider" do
    it "returns the set provider" do
      provider = Riffer::Providers::Mock.new
      klass = evaluator_subclass { judge_provider provider }

      expect(klass.judge_provider).must_be_same_as provider
    end

    it "returns nil when not set" do
      expect(evaluator_class.judge_provider).must_be_nil
    end
  end

  describe ".judge_structured_output_strategy" do
    it "returns the set strategy" do
      klass = evaluator_subclass { judge_structured_output_strategy :prompted }

      expect(klass.judge_structured_output_strategy).must_equal :prompted
    end

    it "returns nil when not set" do
      expect(evaluator_class.judge_structured_output_strategy).must_be_nil
    end
  end

  describe ".identifier" do
    it "derives the identifier from the class name" do
      expect(IdentifierTestEvaluator.identifier).must_equal "identifier_test_evaluator"
    end

    it "returns the set identifier" do
      klass = evaluator_subclass { identifier "accuracy" }

      expect(klass.identifier).must_equal "accuracy"
    end

    it "falls back to the default identifier for anonymous classes" do
      expect(evaluator_class.identifier).must_equal "riffer/judge"
    end
  end

  describe "#evaluate" do
    it "raises NotImplementedError when instructions not set and evaluate not overridden" do
      anon_class = evaluator_subclass do
        higher_is_better true
      end

      evaluator = anon_class.new

      expect { evaluator.evaluate(input: "test", output: "test") }.must_raise(NotImplementedError)
    end

    it "calls judge with instructions when instructions are set" do
      klass = evaluator_subclass do
        instructions "Evaluate quality."
        judge_model JUDGE_MODEL
      end

      stub_judge(judge_response(score: 0.8, reason: "Good"))
      evaluator = klass.new

      result = evaluator.evaluate(input: "test input", output: "test output")

      expect(result.score).must_equal 0.8
      expect(result.reason).must_equal "Good"
    end

    it "formats array input as labeled messages" do
      klass = evaluator_subclass do
        instructions "Evaluate quality."
        judge_model JUDGE_MODEL
      end

      providers = stub_judge(judge_response(score: 0.8, reason: "Good"))
      evaluator = klass.new

      messages = [
        { role: "user", content: "What is Ruby?" },
        { role: "assistant", content: "Ruby is a programming language." },
        { role: "user", content: "Tell me more." },
      ]

      evaluator.evaluate(input: messages, output: "test output")
      prompt = providers.last.calls.last[:messages].last[:content]

      expect(prompt).must_include "user: What is Ruby?\n\n" \
                                  "assistant: Ruby is a programming language.\n\nuser: Tell me more."
    end

    it "passes ground_truth to judge" do
      klass = evaluator_subclass do
        instructions "Compare to ground truth."
        judge_model JUDGE_MODEL
      end

      stub_judge(judge_response(score: 0.95, reason: "Matches"))
      evaluator = klass.new

      result = evaluator.evaluate(input: "question", output: "answer", ground_truth: "expected")

      expect(result.score).must_equal 0.95
    end

    it "captures the judge's token usage on the result" do
      klass = evaluator_subclass do
        instructions "Evaluate quality."
        judge_model JUDGE_MODEL
      end

      usage = Riffer::Providers::TokenUsage.new(input_tokens: 30, output_tokens: 12)
      stub_judge(judge_response(score: 0.8, reason: "Good", token_usage: usage))
      evaluator = klass.new

      result = evaluator.evaluate(input: "test input", output: "test output")

      expect(result.token_usage.total_tokens).must_equal 42
    end
  end

  describe "#judge (protected)" do
    it "judges as the evaluator's identifier" do
      judge = IdentifierTestEvaluator.new.send(:judge)

      expect(judge.identifier).must_equal "identifier_test_evaluator"
    end

    it "falls back to Riffer::Evals.config.judge_model" do
      Riffer::Evals.config.judge_model = JUDGE_MODEL
      klass = evaluator_subclass { instructions "Evaluate quality." }

      expect(klass.new.send(:judge).model).must_equal JUDGE_MODEL
    end

    it "falls back to Riffer::Evals.config.judge_structured_output_strategy" do
      Riffer::Evals.config.judge_structured_output_strategy = :prompted
      klass = evaluator_subclass { judge_model JUDGE_MODEL }

      expect(klass.new.send(:judge).structured_output_strategy).must_equal :prompted
    end

    it "prefers the evaluator's strategy over the config's" do
      Riffer::Evals.config.judge_structured_output_strategy = :native
      klass = evaluator_subclass do
        judge_model JUDGE_MODEL
        judge_structured_output_strategy :prompted
      end

      expect(klass.new.send(:judge).structured_output_strategy).must_equal :prompted
    end

    it "has no provider when none is set" do
      klass = evaluator_subclass { judge_model JUDGE_MODEL }

      expect(klass.new.send(:judge).provider).must_be_nil
    end

    it "uses the provider set on the class" do
      class_provider = Riffer::Providers::Mock.new
      klass = evaluator_subclass do
        judge_model JUDGE_MODEL
        judge_provider class_provider
      end

      expect(klass.new.send(:judge).provider).must_be_same_as class_provider
    end

    it "prefers the constructor's provider over the class's" do
      provider = Riffer::Providers::Mock.new
      klass = evaluator_subclass do
        judge_model JUDGE_MODEL
        judge_provider Riffer::Providers::Mock.new
      end

      expect(klass.new(provider: provider).send(:judge).provider).must_be_same_as provider
    end

    it "raises Riffer::ArgumentError when no judge model is configured" do
      klass = evaluator_subclass { instructions "Evaluate quality." }

      expect { klass.new.send(:judge) }.must_raise Riffer::ArgumentError
    end
  end

  describe "#result (protected)" do
    it "creates a Result with correct attributes" do
      klass = evaluator_subclass do
        higher_is_better true

        def evaluate(input:, output:, ground_truth: nil, messages: [])
          result(score: 0.9, reason: "Good")
        end
      end

      evaluator = klass.new
      result = evaluator.evaluate(input: "test", output: "test")

      expect(result.evaluator).must_equal klass
      expect(result.score).must_equal 0.9
      expect(result.reason).must_equal "Good"
      expect(result.metadata).must_equal({})
      expect(result.higher_is_better).must_equal true
    end

    it "creates a Result with higher_is_better from evaluator" do
      klass = evaluator_subclass do
        higher_is_better false

        def evaluate(input:, output:, ground_truth: nil, messages: [])
          result(score: 0.1, reason: "Low toxicity")
        end
      end

      evaluator = klass.new
      result = evaluator.evaluate(input: "test", output: "test")

      expect(result.higher_is_better).must_equal false
    end
  end
end
