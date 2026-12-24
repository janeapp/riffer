# frozen_string_literal: true
# rbs_inline: enabled

module Riffer::Helpers::Validate
  extend self

  # The error names the class, not the value, so a misassigned secret never
  # lands in a log.
  #
  # @rbs value: untyped
  # @rbs attribute: String
  # @rbs return: String?
  def optional_string(value, attribute:)
    return value if value.nil? || value.is_a?(String)

    raise Riffer::ArgumentError, "#{attribute} must be a String or nil, got #{value.class}"
  end

  # @rbs value: untyped
  # @rbs attribute: String
  # @rbs return: Hash[String, String]
  def string_hash(value, attribute:)
    return value if value.is_a?(Hash) && value.all? { |pair| pair.all?(String) }

    got = value.is_a?(Hash) ? value.transform_values(&:class) : value.class
    raise Riffer::ArgumentError, "#{attribute} must map Strings to Strings, got #{got}"
  end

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
