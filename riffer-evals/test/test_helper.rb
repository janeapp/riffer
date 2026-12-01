# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)

require "json"
require "minitest/autorun"
require "minitest/spec"

require "riffer/evals"
require "riffer/testing/minitest"

Riffer.config.deprecations = :raise

JUDGE_MODEL = "judge_mock/eval-model"

module JudgeStubCleanup
  def after_teardown
    Riffer::Providers::Repository.unregister(:judge_mock)
    Riffer::Evals.instance_variable_set(:@config, nil)
    super
  end
end

Minitest::Test.include(JudgeStubCleanup)

def evaluator_subclass(&)
  Class.new(Riffer::Evals::Evaluator, &)
end

def judge_response(score:, reason:, token_usage: nil)
  { content: JSON.generate({ score: score, reason: reason }), token_usage: token_usage }
end

def stub_judge(*responses)
  providers = []
  provider_class = Class.new(Riffer::Providers::Mock) do
    # Each judge call builds its own agent and so its own provider, so every
    # provider instance replays the same responses.
    define_method(:initialize) do
      super(responses: responses)
      providers << self
    end
  end
  Riffer::Providers::Repository.register(:judge_mock) { provider_class }
  providers
end
