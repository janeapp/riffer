# frozen_string_literal: true
# rbs_inline: enabled

require "base64"
require "uri"

class Riffer::Messages::User::FilePart
  # @rbs @url_string: String?
  # @rbs @data: String?
  # @rbs @downloaded_data: String?
  # @rbs @data_bytes: String?
  # @rbs @bytes: String?
  # @rbs @encoded_bytes: String?

  MEDIA_TYPES = {
    ".jpg" => "image/jpeg",
    ".jpeg" => "image/jpeg",
    ".png" => "image/png",
    ".gif" => "image/gif",
    ".webp" => "image/webp",
    ".pdf" => "application/pdf",
    ".txt" => "text/plain",
    ".md" => "text/plain",
    ".csv" => "text/csv",
    ".html" => "text/html",
  }.freeze #: Hash[String, String]

  SUPPORTED_MEDIA_TYPES = MEDIA_TYPES.values.uniq.freeze #: Array[String]
  SHA256_PATTERN = /\A[0-9a-f]{64}\z/i #: Regexp

  attr_reader :media_type #: String # @dynamic media_type

  attr_reader :filename #: String? # @dynamic filename

  attr_reader :sha256 #: String? # @dynamic sha256

  # +bytes+ is held, not copied, so a large file isn't duplicated in memory;
  # don't mutate it afterwards: base64 providers encode it once and keep
  # sending that encoding.
  #--
  #: (media_type: String, ?data: String?, ?bytes: String?, ?filename: String?, ?url: String?, ?sha256: String?) -> void
  def initialize(media_type:, data: nil, bytes: nil, filename: nil, url: nil, sha256: nil)
    raise Riffer::ArgumentError, "Either data, bytes or url must be provided" if data.nil? && bytes.nil? && url.nil?
    raise Riffer::ArgumentError, "bytes cannot be combined with data" if data && bytes

    assign_metadata(media_type: media_type, filename: filename, sha256: sha256)
    @data = data
    @bytes = bytes
    @url_string = url
  end

  #--
  #: (String, ?media_type: String?, ?filename: String?, ?sha256: String?) -> Riffer::Messages::User::FilePart
  def self.from_url(url, media_type: nil, filename: nil, sha256: nil)
    new(url: url, media_type: media_type || detect_media_type(url), filename: filename, sha256: sha256)
  end

  #--
  #: ((Hash[Symbol, untyped] | Riffer::Messages::User::FilePart)) -> Riffer::Messages::User::FilePart
  def self.from_hash(file)
    return file if file.is_a?(Riffer::Messages::User::FilePart)

    url = file[:url]
    data = file[:data]
    bytes = file[:bytes]
    media_type = file[:media_type]
    filename = file[:filename]
    sha256 = file[:sha256]

    if url
      new(url: url, data: data, bytes: bytes, media_type: media_type || detect_media_type(url), filename: filename,
          sha256: sha256,)
    elsif (data || bytes) && media_type
      new(data: data, bytes: bytes, media_type: media_type, filename: filename, sha256: sha256)
    elsif media_type
      without_content(media_type: media_type, filename: filename, sha256: sha256)
    else
      raise Riffer::ArgumentError, "File hash must include :url or :media_type"
    end
  end

  # The file #to_h writes for a +bytes:+ file without a URL, which +new+
  # rejects: it has no content until #with_bytes re-attaches it.
  #--
  #: (media_type: String, filename: String?, sha256: String?) -> Riffer::Messages::User::FilePart
  def self.without_content(media_type:, filename:, sha256:)
    allocate.tap { |part| part.send(:assign_metadata, media_type: media_type, filename: filename, sha256: sha256) }
  end
  private_class_method :without_content

  #--
  #: (String) -> String
  def self.detect_media_type(url)
    ext = ::File.extname(URI.parse(url).path.to_s).downcase
    MEDIA_TYPES.fetch(ext) { raise Riffer::ArgumentError, "Cannot detect media type from URL; provide media_type explicitly" }
  end
  private_class_method :detect_media_type

  #--
  #: () -> String?
  def data
    bytes = @bytes
    return @encoded_bytes ||= Base64.strict_encode64(bytes) if bytes

    return @data if @data

    raw = @data_bytes
    @downloaded_data ||= Base64.strict_encode64(raw) if raw
    @downloaded_data
  end

  #: () -> String?
  def data_bytes
    return @bytes if @bytes
    return @data_bytes if @data_bytes

    encoded = data
    return nil unless encoded

    @data_bytes = Base64.strict_decode64(encoded.gsub(/\s/, ""))
  rescue ArgumentError
    raise Riffer::FileEncodingError, "Invalid base64 data"
  end

  #: (String) -> void
  def cache_data_bytes(bytes)
    @data_bytes = bytes
  end

  #: () -> bool
  def inline_data?
    !!(@data || @bytes)
  end

  # False only for a file loaded from a #to_h hash that left its +bytes:+ out;
  # providers refuse to send it until #with_bytes re-attaches them.
  #--
  #: () -> bool
  def content?
    inline_data? || url?
  end

  #: (String) -> Riffer::Messages::User::FilePart
  def with_bytes(bytes)
    self.class.new(media_type: media_type, bytes: bytes, filename: filename, url: url, sha256: sha256)
  end

  # +delivery+ is a Riffer::Providers::Base#file_delivery result.
  #--
  #: (Symbol) -> bool
  def missing_data_for?(delivery)
    case delivery
    when :base64 then data.nil?
    when :bytes then data_bytes.nil?
    else false
    end
  end

  #--
  #: (String) -> void
  def cache_downloaded_data(data)
    @downloaded_data = data
  end

  #--
  #: () -> String?
  def url
    @url_string
  end

  #--
  #: () -> bool
  def url?
    !@url_string.nil?
  end

  #--
  #: () -> bool
  def image?
    media_type.start_with?("image/")
  end

  #--
  #: () -> bool
  def document?
    !image?
  end

  #--
  #: () -> bool
  def text?
    media_type.start_with?("text/")
  end

  # The first extension registered for the media type, e.g. ".jpg" for image/jpeg.
  #--
  #: () -> String
  def extension
    MEDIA_TYPES.key(media_type).to_s
  end

  #--
  #: () -> Hash[Symbol, untyped]
  def to_h
    hash = { media_type: media_type } #: Hash[Symbol, untyped]
    # Downloaded data and +bytes:+ content (raw or encoded) are left out so
    # persisted history stays free of file content; the in-memory copies
    # still spare refetching or re-encoding on every turn.
    hash[:data] = @data if @data
    hash[:url] = @url_string if @url_string
    hash[:filename] = filename if filename
    hash[:sha256] = sha256 if sha256
    hash
  end

  private

  #--
  #: (media_type: String, filename: String?, sha256: String?) -> void
  def assign_metadata(media_type:, filename:, sha256:)
    unless SUPPORTED_MEDIA_TYPES.include?(media_type)
      raise Riffer::ArgumentError,
            "Unsupported media type: #{media_type}"
    end
    unless sha256.nil? || (sha256.is_a?(String) && sha256.match?(SHA256_PATTERN))
      raise Riffer::ArgumentError,
            "Invalid sha256: #{sha256}"
    end

    @media_type = media_type
    @filename = filename
    @sha256 = sha256&.downcase
  end
end
