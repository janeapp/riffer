# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Evals::Judge
  EVALUATION = Riffer::Params.new.tap do |params|
    params.required :score, :number, description: "Evaluation score between 0.0 and 1.0"
    params.required :reason, :string, description: "Brief explanation for the score"
  end #: Riffer::Params
  private_constant :EVALUATION

  attr_reader :model #: String # @dynamic model
  attr_reader :identifier #: String # @dynamic identifier
  attr_reader :structured_output_strategy #: Symbol # @dynamic structured_output_strategy
  attr_reader :provider #: (Riffer::Providers::Base | Proc)? # @dynamic provider

  # @rbs model: String
  # @rbs identifier: String
  # @rbs structured_output_strategy: Symbol
  # @rbs provider: (Riffer::Providers::Base | Proc)?
  # @rbs return: void
  def initialize(
    model:,
    identifier: Riffer::Evals::Evaluator::DEFAULT_IDENTIFIER,
    structured_output_strategy: :native,
    provider: nil
  )
    @model = model
    @identifier = identifier
    @structured_output_strategy = structured_output_strategy
    @provider = provider
  end

  # @rbs instructions: String
  # @rbs input: String
  # @rbs output: String
  # @rbs ground_truth: String?
  # @rbs return: Hash[Symbol, untyped]
  def evaluate(instructions:, input:, output:, ground_truth: nil)
    config = Riffer::Agent::Config.new(
      identifier: identifier,
      model: model,
      provider: provider,
      instructions: build_system_message(instructions),
      structured_output: EVALUATION,
      structured_output_strategy: structured_output_strategy,
    )
    response = Riffer::Agent.new(config: config).generate(
      build_user_message(input: input, output: output, ground_truth: ground_truth),
      tags: { kind: "judge" },
    )

    evaluation = response.structured_output
    outcome = response.outcome
    raise Riffer::Error, "Invalid judge response: #{outcome.detail || outcome.reason}" unless evaluation

    { score: evaluation[:score].to_f, reason: evaluation[:reason], token_usage: response.token_usage }
  end

  private

  # @rbs instructions: String
  # @rbs return: String
  def build_system_message(instructions)
    <<~SYSTEM.strip
      You are an evaluation assistant. Score the output based on the instructions below.

      #{instructions}

      Respond with your score and the reasoning behind it.
    SYSTEM
  end

  # @rbs input: String
  # @rbs output: String
  # @rbs ground_truth: String?
  # @rbs return: String
  def build_user_message(input:, output:, ground_truth: nil)
    [
      "## Input\n\n#{input}",
      "## Output\n\n#{output}",
      ("## Ground Truth\n\n#{ground_truth}" if ground_truth),
    ].compact.join("\n\n")
  end
end
