# frozen_string_literal: true

require "test_helper"

describe Riffer::Evals::Judge do
  describe "#initialize" do
    it "sets the model" do
      judge = Riffer::Evals::Judge.new(model: JUDGE_MODEL)

      expect(judge.model).must_equal JUDGE_MODEL
    end

    it "defaults the identifier" do
      judge = Riffer::Evals::Judge.new(model: JUDGE_MODEL)

      expect(judge.identifier).must_equal "riffer/judge"
    end

    it "defaults the structured output strategy to native" do
      judge = Riffer::Evals::Judge.new(model: JUDGE_MODEL)

      expect(judge.structured_output_strategy).must_equal :native
    end

    it "defaults the provider to nil" do
      judge = Riffer::Evals::Judge.new(model: JUDGE_MODEL)

      expect(judge.provider).must_be_nil
    end
  end

  describe "#evaluate" do
    it "evaluates with instructions, input, and output" do
      stub_judge(judge_response(score: 0.85, reason: "Good response."))
      judge = Riffer::Evals::Judge.new(model: JUDGE_MODEL)

      result = judge.evaluate(
        instructions: "Assess answer relevancy.",
        input: "What is Ruby?",
        output: "Ruby is a programming language.",
      )

      expect(result).must_equal({ score: 0.85, reason: "Good response.", token_usage: nil })
    end

    it "returns token usage from the judge's response" do
      usage = Riffer::Providers::TokenUsage.new(input_tokens: 42, output_tokens: 7)
      stub_judge(judge_response(score: 0.85, reason: "Good response.", token_usage: usage))
      judge = Riffer::Evals::Judge.new(model: JUDGE_MODEL)

      result = judge.evaluate(instructions: "Assess.", input: "What is Ruby?", output: "A language.")

      expect(result[:token_usage].total_tokens).must_equal 49
    end

    it "returns the score as a Float" do
      stub_judge(judge_response(score: 1, reason: "Perfect."))
      judge = Riffer::Evals::Judge.new(model: JUDGE_MODEL)

      result = judge.evaluate(instructions: "Assess.", input: "What is Ruby?", output: "A language.")

      expect(result[:score]).must_be_instance_of Float
    end

    it "sends the instructions, input, output and ground truth to the judge" do
      providers = stub_judge(judge_response(score: 0.9, reason: "Matches ground truth."))
      judge = Riffer::Evals::Judge.new(model: JUDGE_MODEL)

      judge.evaluate(
        instructions: "Compare output to ground truth.",
        input: "What is the capital of France?",
        output: "Paris is the capital.",
        ground_truth: "Paris",
      )

      system, user = providers.last.calls.last[:messages]

      expect(system[:content]).must_include "Compare output to ground truth."
      expect(user[:content]).must_equal "## Input\n\nWhat is the capital of France?\n\n" \
                                        "## Output\n\nParis is the capital.\n\n## Ground Truth\n\nParis"
    end

    it "tags its calls with the judge kind and its identifier" do
      providers = stub_judge(judge_response(score: 0.85, reason: "Good response."))
      judge = Riffer::Evals::Judge.new(model: JUDGE_MODEL, identifier: "accuracy_evaluator")

      judge.evaluate(instructions: "Assess.", input: "What is Ruby?", output: "A language.")

      expect(providers.last.calls.last[:tags]).must_equal({ "kind" => "judge", "agent" => "accuracy_evaluator" })
    end

    it "calls the provider it was given instead of the model prefix's" do
      prefix_providers = stub_judge(judge_response(score: 0.1, reason: "Wrong account."))
      provider = Riffer::Providers::Mock.new(responses: [judge_response(score: 0.85, reason: "Good response.")])
      judge = Riffer::Evals::Judge.new(model: JUDGE_MODEL, provider: provider)

      result = judge.evaluate(instructions: "Assess.", input: "What is Ruby?", output: "A language.")

      expect(result[:score]).must_equal 0.85
      expect(provider.calls.last[:model]).must_equal "eval-model"
      expect(prefix_providers).must_be_empty
    end

    it "calls the provider a Proc returns" do
      provider = Riffer::Providers::Mock.new(responses: [judge_response(score: 0.85, reason: "Good response.")])
      judge = Riffer::Evals::Judge.new(model: JUDGE_MODEL, provider: -> { provider })

      result = judge.evaluate(instructions: "Assess.", input: "What is Ruby?", output: "A language.")

      expect(result[:score]).must_equal 0.85
    end

    it "sends the score schema through the native structured output field by default" do
      providers = stub_judge(judge_response(score: 0.85, reason: "Good response."))
      judge = Riffer::Evals::Judge.new(model: JUDGE_MODEL)

      judge.evaluate(instructions: "Assess.", input: "What is Ruby?", output: "A language.")

      expect(providers.last.calls.last.key?(:structured_output)).must_equal true
    end

    it "puts the score schema in the prompt with the prompted strategy" do
      providers = stub_judge(judge_response(score: 0.85, reason: "Good response."))
      judge = Riffer::Evals::Judge.new(model: JUDGE_MODEL, structured_output_strategy: :prompted)

      result = judge.evaluate(instructions: "Assess.", input: "What is Ruby?", output: "A language.")
      call = providers.last.calls.last

      expect(call.key?(:structured_output)).must_equal false
      expect(call[:messages].last[:content]).must_include "score"
      expect(result[:score]).must_equal 0.85
    end

    it "raises Riffer::ArgumentError for an unknown structured output strategy" do
      judge = Riffer::Evals::Judge.new(model: JUDGE_MODEL, structured_output_strategy: :magic)

      expect do
        judge.evaluate(instructions: "Assess.", input: "What is Ruby?", output: "A language.")
      end.must_raise Riffer::ArgumentError
    end

    it "raises Riffer::Error when the judge's answer doesn't match the schema" do
      stub_judge({ content: "Looks good to me." })
      judge = Riffer::Evals::Judge.new(model: JUDGE_MODEL)

      error = expect do
        judge.evaluate(instructions: "Assess.", input: "What is Ruby?", output: "A language.")
      end.must_raise Riffer::Error

      expect(error.message).must_match(/\AInvalid judge response: /)
    end

    it "raises Riffer::ArgumentError for a model string without a provider" do
      judge = Riffer::Evals::Judge.new(model: "invalid-format")

      error = expect do
        judge.evaluate(instructions: "Assess.", input: "What is Ruby?", output: "A language.")
      end.must_raise Riffer::ArgumentError

      expect(error.message).must_match(/Invalid model string: invalid-format/)
    end
  end
end
