# frozen_string_literal: true
# rbs_inline: enabled

require "faraday"
require "json"
require "securerandom"

# A JSON request body that reads its large strings from the params that already
# hold them, instead of copying them into one serialized String.
class Riffer::HTTP::JSONBody
  MIN_STREAMED_BYTES = 65_536 #: Integer

  # A String#count set: anything but printable ASCII without the quote and
  # backslash, which JSON sends as they are.
  NOT_VERBATIM = "^ !#-[]-~" #: String

  # A retry may start while the last attempt is still reading the body, or after
  # it stopped halfway, so attempts can't share a read position.
  class FreshReader < Faraday::Middleware
    # @rbs env: Faraday::Env
    # @rbs return: void
    def on_request(env)
      # The stubs type the body as a String.
      request = env #: untyped
      body = request.body
      return unless body.is_a?(Riffer::HTTP::JSONBody)

      request.body = body.dup.tap(&:rewind)
      # Middleware before this one may have replaced the body, which changes its length.
      request.request_headers["content-length"] = body.size.to_s
    end
  end

  # @rbs @parts: Array[String]
  # @rbs @index: Integer
  # @rbs @offset: Integer

  attr_reader :size #: Integer # @dynamic size

  # @rbs params: Hash[Symbol, untyped]
  # @rbs return: Riffer::HTTP::JSONBody?
  def self.build(params)
    placeholder = SecureRandom.hex(16)
    strings = [] #: Array[String]
    skeleton = extract(params, placeholder, strings)
    return if strings.empty?

    # Numbered, because a replaced to_json may drop or reorder values.
    segments = skeleton.to_json.split(/#{placeholder}-(\d+)-/)
    parts = segments.each_slice(2).flat_map do |json, index|
      # Binary, because bytesplice rejects a slice that ends inside a multibyte character.
      index ? [json.b, strings.fetch(index.to_i)] : [json.b]
    end
    new(parts)
  end

  # @rbs value: untyped
  # @rbs placeholder: String
  # @rbs strings: Array[String]
  # @rbs return: untyped
  def self.extract(value, placeholder, strings)
    case value
    when Hash then value.transform_values { |item| extract(item, placeholder, strings) }
    when Array then value.map { |item| extract(item, placeholder, strings) }
    when Riffer::HTTP::DataURI
      return value unless streamable?(value.data)

      strings << value.data
      "#{value.prefix}#{placeholder}-#{strings.size - 1}-"
    when String
      return value unless streamable?(value)

      strings << value
      "#{placeholder}-#{strings.size - 1}-"
    else value
    end
  end

  # @rbs string: String
  # @rbs return: bool
  def self.streamable?(string)
    # ascii_only? goes first because count raises on UTF-16; count allocates nothing.
    string.bytesize >= MIN_STREAMED_BYTES && string.ascii_only? && string.count(NOT_VERBATIM).zero?
  end

  private_class_method :extract, :streamable?

  # @rbs parts: Array[String]
  # @rbs return: void
  def initialize(parts)
    @parts = parts
    @size = parts.sum(&:bytesize)
    rewind
  end

  # Follows IO#read, except that a read may stop short of +length+ before the end.
  #
  # @rbs length: Integer?
  # @rbs buffer: String?
  # @rbs return: String?
  def read(length = nil, buffer = nil)
    return read_rest(buffer) unless length

    if @index == @parts.size
      buffer&.clear
      return length.zero? ? "".b : nil
    end

    part = @parts.fetch(@index)
    count = [length, part.bytesize - @offset].min
    buffer ||= String.new(capacity: count)
    buffer.force_encoding(Encoding::BINARY)
    # IO.copy_stream reuses one buffer, so copying into it allocates nothing.
    buffer.bytesplice(0, buffer.bytesize, part, @offset, count)

    @offset += count
    if @offset == part.bytesize
      @index += 1
      @offset = 0
    end
    buffer
  end

  # @rbs return: Integer
  def rewind
    @index = 0
    @offset = 0
  end

  # The whole JSON, for middleware that writes the body to an IO, such as gzip.
  #
  # @rbs return: String
  def to_s
    @parts.join.force_encoding(Encoding::UTF_8)
  end

  # Body-logging middleware would otherwise print the whole payload.
  #
  # @rbs return: String
  def inspect
    "#<#{self.class.name} size=#{size}>"
  end

  private

  # @rbs buffer: String?
  # @rbs return: String
  def read_rest(buffer)
    rest = @parts.drop(@index)
    rest[0] = rest.fetch(0).byteslice(@offset..).to_s unless rest.empty?
    @index = @parts.size
    @offset = 0

    json = rest.join.force_encoding(Encoding::UTF_8)
    buffer ? buffer.replace(json) : json
  end
end
