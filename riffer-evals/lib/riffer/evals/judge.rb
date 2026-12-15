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
  attr_reader :tags #: Hash[(String | Symbol), untyped] # @dynamic tags

  #--
  #: (model: String, ?identifier: String, ?structured_output_strategy: Symbol, ?tags: Hash[(String | Symbol), untyped]) -> void
  def initialize(model:, identifier: Riffer::Evals::Evaluator::DEFAULT_IDENTIFIER, structured_output_strategy: :native,
                 tags: {})
    @model = model
    @identifier = identifier
    @structured_output_strategy = structured_output_strategy
    @tags = tags
  end

  #--
  #: (instructions: String, input: String, output: String, ?ground_truth: String?) -> Hash[Symbol, untyped]
  def evaluate(instructions:, input:, output:, ground_truth: nil)
    config = Riffer::Agent::Config.new(
      identifier: identifier,
      model: model,
      instructions: build_system_message(instructions),
      structured_output: EVALUATION,
      structured_output_strategy: structured_output_strategy,
    )
    response = Riffer::Agent.new(config: config).generate(
      build_user_message(input: input, output: output, ground_truth: ground_truth),
      tags: tags.merge(kind: "judge"),
    )

    evaluation = response.structured_output
    outcome = response.outcome
    raise Riffer::Error, "Invalid judge response: #{outcome.detail || outcome.reason}" unless evaluation

    { score: evaluation[:score].to_f, reason: evaluation[:reason], token_usage: response.token_usage }
  end

  private

  #--
  #: (String) -> String
  def build_system_message(instructions)
    <<~SYSTEM.strip
      You are an evaluation assistant. Score the output based on the instructions below.

      #{instructions}

      Respond with your score and the reasoning behind it.
    SYSTEM
  end

  #--
  #: (input: String, output: String, ?ground_truth: String?) -> String
  def build_user_message(input:, output:, ground_truth: nil)
    [
      "## Input\n\n#{input}",
      "## Output\n\n#{output}",
      ("## Ground Truth\n\n#{ground_truth}" if ground_truth),
    ].compact.join("\n\n")
  end
end
