# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Evals::Config
  attr_reader :judge_model #: String? # @dynamic judge_model
  attr_accessor :judge_structured_output_strategy #: Symbol # @dynamic judge_structured_output_strategy, judge_structured_output_strategy=

  #--
  # @rbs return: void
  def initialize
    @judge_model = nil
    @judge_structured_output_strategy = :native
  end

  #--
  # @rbs value: untyped
  # @rbs return: void
  def judge_model=(value)
    @judge_model = value.nil? ? nil : validate_model_id(value)
  end

  private

  #--
  # @rbs value: untyped
  # @rbs return: String
  def validate_model_id(value)
    segments = value.to_s.split("/", 2)
    valid = value.is_a?(String) && segments.length == 2 && segments.none? { |segment| segment.strip.empty? }
    return value if valid

    raise Riffer::ArgumentError, "judge_model must be in \"provider/model\" form, got #{value.inspect}"
  end
end
