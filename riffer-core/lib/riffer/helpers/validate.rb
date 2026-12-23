# frozen_string_literal: true
# rbs_inline: enabled

module Riffer::Helpers::Validate
  extend self

  # The error names the class, not the value, so a misassigned secret never
  # lands in a log.
  #--
  # @rbs value: untyped
  # @rbs attribute: String
  # @rbs return: String?
  def optional_string(value, attribute:)
    return value if value.nil? || value.is_a?(String)

    raise Riffer::ArgumentError, "#{attribute} must be a String or nil, got #{value.class}"
  end

  #--
  # @rbs value: untyped
  # @rbs attribute: String
  # @rbs return: String
  def model_id(value, attribute:)
    segments = value.to_s.split("/", 2)
    valid = value.is_a?(String) && segments.length == 2 && segments.none? { |segment| segment.strip.empty? }
    return value if valid

    raise Riffer::ArgumentError, "#{attribute} must be in \"provider/model\" form, got #{value.inspect}"
  end
end
