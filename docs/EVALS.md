# Evals

Evals let you measure the quality of agent outputs using LLM-as-judge evaluations. They ship in the `riffer-evals` gem, an add-on to riffer that Jane maintains in the same repo (see [Stability → Packages](STABILITY.md#packages)).

## When to Use Evals

Use evals when you need to measure agent quality objectively — after changing instructions, switching models, or before deploying to production. Evals catch regressions that manual testing misses because LLM outputs are non-deterministic.

> **Tip:** See [`riffer-evals/examples/evaluators/`](https://github.com/janeapp/riffer/tree/main/riffer-evals/examples/evaluators) for ready-to-use reference implementations you can copy into your project.

## Overview

`riffer-evals` provides a framework for evaluating agent responses against configurable quality evaluators. It uses an LLM-as-judge approach where a separate model evaluates the outputs of your agents.

Key concepts:

- **Evaluators** - Classes that evaluate input/output pairs and return scores
- **Scenarios** - Input/ground-truth pairs that define what to test
- **EvaluatorRunner** - Orchestrates running evaluators across scenarios
- **Results** - Per-scenario and aggregate evaluation scores

## Installation

Add the gem to your Gemfile alongside riffer:

```ruby
gem "riffer"
gem "riffer-evals"
```

Bundler requires it for you. Without Bundler's auto-require, load it with `require "riffer/evals"`, which also loads riffer.

## Quick Start

```ruby
# 1. Configure the judge model
Riffer::Evals.config.judge_model = "anthropic/claude-opus-4-5-20251101"

# 2. Define your agent
class MyAgent < Riffer::Agent
  model "anthropic/claude-haiku-4-5-20251001"
  instructions "You are a helpful assistant."
end

# 3. Run evals
result = Riffer::Evals::EvaluatorRunner.run(
  agent: MyAgent,
  scenarios: [
    { input: "What is Ruby?", ground_truth: "A programming language" },
    { input: "What is Python?" }
  ],
  evaluators: [AnswerRelevancyEvaluator]
)

result.scores   # => { AnswerRelevancyEvaluator => 0.85 }
```

## Configuration

Before using evals, configure the judge model:

```ruby
Riffer::Evals.configure do |config|
  config.judge_model = "anthropic/claude-opus-4-5-20251101"
end
```

The judge model is the LLM that evaluates agent outputs. You can use any provider configured through [`Riffer.configure`](CONFIGURATION.md). `judge_model` is the default for evaluators that don't set their own. It must be a `provider/model` string or `nil` (the default); anything else raises `Riffer::ArgumentError`.

The judge returns its score through [structured output](AGENTS.md#structured_output), sent through the provider's native structured-output field by default. If your judge model rejects that field, switch to the experimental [prompted strategy](AGENTS.md#structured-output-strategy-experimental):

```ruby
Riffer::Evals.configure do |config|
  config.judge_structured_output_strategy = :prompted
end
```

`judge_structured_output_strategy` is `:native` by default, and evaluators can override it. An unknown strategy raises `Riffer::ArgumentError` when the judge runs.

### Judge provider

The judge gets its provider from the judge model's prefix and the global config. To use a different account, set `judge_provider` on the evaluator. The runner uses it too:

```ruby
class SupportQualityEvaluator < Riffer::Evals::Evaluator
  judge_model "anthropic/claude-opus-4-5-20251101"
  judge_provider Riffer::Providers::Anthropic.new(api_key: ENV.fetch("EVALS_ANTHROPIC_KEY"))
  instructions "Assess how well the response answers a support question."
end
```

It takes a provider instance or a lambda that returns one. The lambda is called on every judge call, and riffer raises `Riffer::ArgumentError` if it returns anything but a provider.

To set the provider for one instance, pass `provider:` to the constructor. It overrides the class's, so a test can judge with the [Mock provider](providers/MOCK_PROVIDER.md):

```ruby
provider = Riffer::Providers::Mock.new
provider.stub_response('{"score": 0.9, "reason": "Answers the question."}')

evaluator = SupportQualityEvaluator.new(provider: provider)
evaluator.evaluate(input: "How do I reset my password?", output: "Go to Settings > Security.").score # => 0.9
```

The judge model is still required, and names the model the provider is asked for. See the agent's [`provider`](AGENTS.md#provider) setting for how the two combine.

## Example Evaluators

Ready-to-use evaluator implementations are available in [`riffer-evals/examples/evaluators/`](https://github.com/janeapp/riffer/tree/main/riffer-evals/examples/evaluators). Copy them into your project and customize as needed.

### AnswerRelevancy

Evaluates how well a response addresses the input question.

- **higher_is_better**: true
- **Score range**: 0.0 to 1.0
- **1.0**: Perfectly relevant, directly addresses the question
- **0.7-0.9**: Mostly relevant with minor tangents
- **0.4-0.6**: Partially relevant, some off-topic content
- **0.1-0.3**: Mostly irrelevant
- **0.0**: Completely irrelevant

## Running Evals

Use `EvaluatorRunner.run` with an agent class, scenarios, and evaluator classes:

```ruby
result = Riffer::Evals::EvaluatorRunner.run(
  agent: MyAgent,
  scenarios: [
    { input: "What is the capital of France?", ground_truth: "Paris" },
    { input: "Explain Ruby blocks." }
  ],
  evaluators: [AnswerRelevancyEvaluator]
)
```

### Context

Pass `context:` to provide context that agents use for dynamic model selection, tool resolution, or tool execution:

```ruby
result = Riffer::Evals::EvaluatorRunner.run(
  agent: MyAgent,
  scenarios: [
    { input: "What is Ruby?" },
    { input: "Premium question", context: { premium: true } }
  ],
  evaluators: [AnswerRelevancyEvaluator],
  context: { premium: false }
)
```

Per-scenario `context` overrides the top-level value. Scenarios without their own `context` inherit the top-level value.

### RunResult

The runner returns a `Riffer::Evals::RunResult`:

```ruby
result.scores                  # => { EvaluatorClass => avg_score } across all scenarios
result.scenario_results        # => Array of ScenarioResult objects
result.token_usage             # => TokenUsage the agent under test spent, summed across scenarios (nil if none reported)
result.evaluator_token_usage   # => TokenUsage the judges spent, summed across scenarios (nil if no judge ran)
result.to_h                    # => Hash representation
```

### ScenarioResult

Each scenario produces a `Riffer::Evals::ScenarioResult`:

```ruby
scenario = result.scenario_results.first
scenario.input                  # => "What is the capital of France?"
scenario.output                 # => "The capital of France is Paris."
scenario.ground_truth           # => "Paris"
scenario.scores                 # => { EvaluatorClass => score } for this scenario
scenario.results                # => Array of Result objects
scenario.messages               # => Array of Message objects (system, user, assistant, tool)
scenario.token_usage            # => TokenUsage the agent under test spent on this scenario (nil if not reported)
scenario.evaluator_token_usage  # => TokenUsage the judges spent on this scenario (nil if no judge ran)
scenario.to_h                   # => Hash representation
```

### Result

Individual evaluation results:

```ruby
r = scenario.results.first
r.evaluator        # => AnswerRelevancyEvaluator
r.score            # => 0.92
r.reason           # => "The response directly addresses..."
r.higher_is_better # => true
r.token_usage      # => TokenUsage for the judge call (nil for rule-based evaluators)
```

`token_usage` is a `Riffer::Providers::TokenUsage`, the same type the agent exposes on `Agent::Response`, so eval usage accumulates with the `+` operator just like agent usage. On a `Result` it's populated for LLM-as-judge evaluators and `nil` for rule-based ones that never call an LLM.

`ScenarioResult` and `RunResult` keep the two sources separate rather than exposing a single total: `token_usage` is what the agent under test spent generating the output, and `evaluator_token_usage` is what the judges spent scoring it. For a combined figure, use `Riffer::Providers::TokenUsage.sum([result.token_usage, result.evaluator_token_usage])`, which [allows for either being `nil`](MESSAGES.md#token-usage-semantics).

## Defining Custom Evaluators

Create evaluators by subclassing `Riffer::Evals::Evaluator`. The simplest approach uses the `instructions` DSL — the base class handles calling the judge automatically:

```ruby
class MedicalAccuracyEvaluator < Riffer::Evals::Evaluator
  higher_is_better true
  judge_model "anthropic/claude-opus-4-5-20251101"  # Optional override

  instructions <<~TEXT
    Assess the medical accuracy of the response.

    Score between 0.0 and 1.0 where:
      - 1.0 = Medically accurate and complete
      - 0.7-0.9 = Mostly accurate with minor omissions
      - 0.4-0.6 = Partially accurate
      - 0.1-0.3 = Mostly inaccurate
      - 0.0 = Completely inaccurate

    When ground truth is provided, compare the response against it.
  TEXT
end
```

The judge receives `input`, `output`, and optionally `ground_truth` alongside your instructions. No manual prompt composition needed.

### Using Custom Evaluators

Pass your custom evaluator class to the runner:

```ruby
result = Riffer::Evals::EvaluatorRunner.run(
  agent: MyAgent,
  scenarios: [{ input: "What are symptoms of flu?" }],
  evaluators: [MedicalAccuracyEvaluator]
)
```

### Evaluator DSL

Class methods:

- `instructions(value)` - Evaluation criteria and scoring rubric (enables default `evaluate`)
- `higher_is_better(value)` - Whether higher scores are better (default: true)
- `judge_model(value)` - Override `Riffer::Evals.config.judge_model`
- `judge_provider(value)` - [Provider](#judge-provider) for judge calls, as an instance or a lambda (default: built from the judge model's prefix)
- `judge_structured_output_strategy(value)` - Override `Riffer::Evals.config.judge_structured_output_strategy` (`:native` or `:prompted`)
- `identifier(value)` - Override the identifier sent with judge calls (default: the snake_cased class name, or `riffer/judge` for an anonymous class)

Instance methods:

- `initialize(provider:)` - Overrides the class's `judge_provider` for this instance
- `evaluate(input:, output:, ground_truth:, messages:)` - Override for custom logic; default calls judge with `instructions`
- `judge` - Returns a Judge instance for LLM-as-judge calls. Each call runs a `Riffer::Agent` with [structured output](AGENTS.md#structured_output) and carries the [tags](AGENTS.md#default-tags) `kind: "judge"` and `agent: <identifier>`
- `result(score:, reason:, metadata:, token_usage:)` - Helper to build Result objects

### Advanced: Custom Evaluate Override

For evaluators that need full control over the evaluation logic, override `evaluate` directly:

```ruby
class CustomEvaluator < Riffer::Evals::Evaluator
  higher_is_better true
  judge_model "anthropic/claude-opus-4-5-20251101"

  def evaluate(input:, output:, ground_truth: nil, messages: [])
    evaluation = judge.evaluate(
      instructions: "Custom evaluation criteria...",
      input: input,
      output: output,
      ground_truth: ground_truth
    )

    result(score: evaluation[:score], reason: evaluation[:reason])
  end
end
```

### Rule-Based Evaluators

Evaluators don't have to use LLM-as-judge:

```ruby
class LengthEvaluator < Riffer::Evals::Evaluator
  higher_is_better true

  def evaluate(input:, output:, ground_truth: nil, messages: [])
    min_length = 50
    max_length = 500

    length = output.length

    if length < min_length
      score = length.to_f / min_length
      reason = "Response too short (#{length} < #{min_length})"
    elsif length > max_length
      score = max_length.to_f / length
      reason = "Response too long (#{length} > #{max_length})"
    else
      score = 1.0
      reason = "Response length is appropriate"
    end

    result(score: score, reason: reason)
  end
end
```

## Example: CI Integration

```ruby
# config/initializers/riffer.rb
Riffer.configure do |config|
  config.anthropic.api_key = ENV["ANTHROPIC_API_KEY"]
end

Riffer::Evals.configure do |config|
  config.judge_model = "anthropic/claude-opus-4-5-20251101"
end

# app/agents/support_agent.rb
class SupportAgent < Riffer::Agent
  model "anthropic/claude-opus-4-5-20251101"
  instructions "You are a helpful customer support agent."
end

# test/evals/support_agent_eval_test.rb
class SupportAgentEvalTest < Minitest::Test
  def test_response_quality
    result = Riffer::Evals::EvaluatorRunner.run(
      agent: SupportAgent,
      scenarios: [
        { input: "How do I reset my password?", ground_truth: "Navigate to Settings > Security > Reset Password" },
        { input: "What are your business hours?" }
      ],
      evaluators: [AnswerRelevancyEvaluator]
    )

    result.scores.each do |evaluator, score|
      assert score >= 0.85, "#{evaluator.name} scored #{score}, expected >= 0.85"
    end
  end
end
```
