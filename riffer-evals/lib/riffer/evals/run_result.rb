# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Evals::RunResult
  attr_reader :scenario_results #: Array[Riffer::Evals::ScenarioResult] # @dynamic scenario_results

  # @rbs scenario_results: Array[Riffer::Evals::ScenarioResult]
  # @rbs return: void
  def initialize(scenario_results:)
    @scenario_results = scenario_results
  end

  # @rbs return: Hash[singleton(Riffer::Evals::Evaluator), Float]
  def scores
    return {} if scenario_results.empty?

    totals = Hash.new(0.0)
    counts = Hash.new(0)

    scenario_results.each do |scenario|
      scenario.scores.each do |evaluator, score|
        totals[evaluator] += score
        counts[evaluator] += 1
      end
    end

    averages = {} #: Hash[singleton(Riffer::Evals::Evaluator), Float]
    totals.each_with_object(averages) do |(evaluator, total), hash|
      hash[evaluator] = total / counts[evaluator]
    end
  end

  # @rbs return: Riffer::Providers::TokenUsage?
  def token_usage
    Riffer::Providers::TokenUsage.sum(scenario_results.map(&:token_usage))
  end

  # @rbs return: Riffer::Providers::TokenUsage?
  def evaluator_token_usage
    Riffer::Providers::TokenUsage.sum(scenario_results.map(&:evaluator_token_usage))
  end

  # @rbs return: Hash[Symbol, untyped]
  def to_h
    {
      scores: scores.transform_keys(&:name),
      scenario_results: scenario_results.map(&:to_h),
      token_usage: token_usage&.to_h,
      evaluator_token_usage: evaluator_token_usage&.to_h,
    }
  end
end
