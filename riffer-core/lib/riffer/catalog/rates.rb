# frozen_string_literal: true
# rbs_inline: enabled

class Riffer::Catalog::Rates
  attr_reader :input #: Float # @dynamic input

  attr_reader :output #: Float # @dynamic output

  attr_reader :cache_read #: Float? # @dynamic cache_read

  attr_reader :cache_write #: Float? # @dynamic cache_write

  #--
  # @rbs input: untyped
  # @rbs output: untyped
  # @rbs cache_read: untyped
  # @rbs cache_write: untyped
  # @rbs return: void
  def initialize(input:, output:, cache_read: nil, cache_write: nil)
    @input = coerce_rate(input, "input")
    @output = coerce_rate(output, "output")
    @cache_read = cache_read.nil? ? nil : coerce_rate(cache_read, "cache_read")
    @cache_write = cache_write.nil? ? nil : coerce_rate(cache_write, "cache_write")
  end

  #--
  # @rbs input_tokens: Integer
  # @rbs output_tokens: Integer
  # @rbs cache_read_tokens: Integer?
  # @rbs cache_write_tokens: Integer?
  # @rbs return: Float
  def cost_for(input_tokens:, output_tokens:, cache_read_tokens: nil, cache_write_tokens: nil)
    read = cache_read_tokens || 0
    write = cache_write_tokens || 0
    uncached = input_tokens - read - write
    uncached = 0 if uncached.negative?

    per_million = (uncached * input) +
                  (read * (cache_read || input)) +
                  (write * (cache_write || input)) +
                  (output_tokens * output)
    per_million / 1_000_000.0
  end

  private

  #--
  # @rbs value: untyped
  # @rbs attribute: String
  # @rbs return: Float
  def coerce_rate(value, attribute)
    number = value
    float = value.is_a?(Numeric) ? number.to_f : nil #: Float?
    unless float&.finite? && float >= 0
      raise Riffer::ArgumentError,
            "#{attribute} rate must be a non-negative number, got #{value.inspect}"
    end

    float
  end
end
