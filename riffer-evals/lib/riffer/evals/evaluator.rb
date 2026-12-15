# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Evals::Evaluator
  # @rbs self.@instructions: String?
  # @rbs self.@higher_is_better: bool?
  # @rbs self.@judge_model: String?
  # @rbs self.@judge_structured_output_strategy: Symbol?
  # @rbs self.@identifier: String?
  # @rbs @judge: Riffer::Evals::Judge?
  # @rbs @judge_tags: Hash[(String | Symbol), untyped]

  DEFAULT_IDENTIFIER = "riffer/judge" #: String

  class << self
    #--
    #: (?String?) -> String?
    def instructions(value = nil)
      return @instructions if value.nil?

      @instructions = value.to_s
    end

    #--
    #: (?bool?) -> bool
    def higher_is_better(value = nil)
      if value.nil?
        current = @higher_is_better
        return true if current.nil?

        return current
      end
      @higher_is_better = value
    end

    #--
    #: (?String?) -> String?
    def judge_model(value = nil)
      return @judge_model if value.nil?

      @judge_model = value.to_s
    end

    #--
    #: (?Symbol?) -> Symbol?
    def judge_structured_output_strategy(value = nil)
      return @judge_structured_output_strategy if value.nil?

      @judge_structured_output_strategy = value
    end

    #--
    #: (?String?) -> String
    def identifier(value = nil)
      return @identifier = value.to_s if value

      # Not memoized, so an anonymous class that is named later derives its
      # real identifier.
      @identifier || derived_identifier
    end

    private

    #--
    #: () -> String
    def derived_identifier
      class_name = name #: String?
      return DEFAULT_IDENTIFIER if class_name.nil?

      class_name.
        gsub("::", "/").
        gsub(/([A-Z]+)([A-Z][a-z])/, '\1_\2').
        gsub(/([a-z\d])([A-Z])/, '\1_\2').
        downcase
    end
  end

  #--
  #: (?judge_tags: Hash[(String | Symbol), untyped]) -> void
  def initialize(judge_tags: {})
    @judge_tags = judge_tags
  end

  #--
  #: (input: String | Array[Hash[Symbol, untyped] | Riffer::Messages::Base], output: String, ?ground_truth: String?, ?messages: Array[Riffer::Messages::Base]) -> Riffer::Evals::Result
  def evaluate(input:, output:, ground_truth: nil, messages: [])
    instr = self.class.instructions
    raise NotImplementedError, "#{self.class} must set instructions or implement #evaluate" unless instr

    evaluation = judge.evaluate(
      instructions: instr,
      input: format_input(input),
      output: output,
      ground_truth: ground_truth,
    )

    result(score: evaluation[:score], reason: evaluation[:reason], token_usage: evaluation[:token_usage])
  end

  private

  #--
  #: (String | Array[Hash[Symbol, untyped] | Riffer::Messages::Base]) -> String
  def format_input(input)
    return input if input.is_a?(String)

    input.map do |msg|
      if msg.is_a?(Hash)
        hash = msg #: Hash[untyped, untyped]
        role = hash[:role] || hash["role"]
        content = hash[:content] || hash["content"]
      else
        role = msg.role
        content = msg.content
      end
      "#{role}: #{content}"
    end.join("\n\n")
  end

  protected

  #--
  #: () -> Riffer::Evals::Judge
  def judge
    @judge ||= begin
      model = self.class.judge_model || Riffer::Evals.config.judge_model
      unless model
        raise Riffer::ArgumentError,
              "No judge model configured. Set judge_model on the evaluator or Riffer::Evals.config.judge_model"
      end

      Riffer::Evals::Judge.new(
        model: model,
        identifier: self.class.identifier,
        structured_output_strategy: self.class.judge_structured_output_strategy ||
          Riffer::Evals.config.judge_structured_output_strategy,
        # A subclass may define initialize without calling super.
        tags: @judge_tags || {},
      )
    end
  end

  #--
  #: (score: Float, ?reason: String?, ?metadata: Hash[Symbol, untyped], ?token_usage: Riffer::Providers::TokenUsage?) -> Riffer::Evals::Result
  def result(score:, reason: nil, metadata: {}, token_usage: nil)
    Riffer::Evals::Result.new(
      evaluator: self.class,
      score: score,
      reason: reason,
      metadata: metadata,
      higher_is_better: self.class.higher_is_better,
      token_usage: token_usage,
    )
  end
end
