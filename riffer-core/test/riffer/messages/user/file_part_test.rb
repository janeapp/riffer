# frozen_string_literal: true

require "test_helper"

describe Riffer::Messages::User::FilePart do
  describe ".new" do
    it "creates a file part with data and media_type" do
      file = Riffer::Messages::User::FilePart.new(data: "aGVsbG8=", media_type: "image/png")

      expect(file.data).must_equal "aGVsbG8="
      expect(file.media_type).must_equal "image/png"
    end

    it "creates a file part with url and media_type" do
      file = Riffer::Messages::User::FilePart.new(url: "https://example.com/image.png", media_type: "image/png")

      expect(file.url).must_equal "https://example.com/image.png"
      expect(file.media_type).must_equal "image/png"
    end

    it "accepts optional filename" do
      file = Riffer::Messages::User::FilePart.new(data: "aGVsbG8=", media_type: "image/png", filename: "photo.png")

      expect(file.filename).must_equal "photo.png"
    end

    it "raises when neither data nor url is provided" do
      error = expect do
        Riffer::Messages::User::FilePart.new(media_type: "image/png")
      end.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/Either data, bytes or url/)
    end

    it "raises when bytes is combined with data" do
      error = expect do
        Riffer::Messages::User::FilePart.new(bytes: "hello", data: "aGVsbG8=", media_type: "text/plain")
      end.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/bytes cannot be combined with data/)
    end

    it "accepts bytes with a url" do
      file = Riffer::Messages::User::FilePart.new(bytes: "hello", url: "https://example.com/a.txt",
                                                  media_type: "text/plain",)

      expect(file.data_bytes).must_equal "hello"
      expect(file.url).must_equal "https://example.com/a.txt"
    end

    it "raises for unsupported media type" do
      error = expect do
        Riffer::Messages::User::FilePart.new(data: "aGVsbG8=", media_type: "video/mp4")
      end.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/Unsupported media type/)
    end

    it "accepts a valid sha256 and downcases it" do
      sha256 = Digest::SHA256.hexdigest("hello").upcase
      file = Riffer::Messages::User::FilePart.new(data: "aGVsbG8=", media_type: "image/png", sha256: sha256)

      expect(file.sha256).must_equal sha256.downcase
    end

    it "raises for a malformed sha256 string" do
      error = expect do
        Riffer::Messages::User::FilePart.new(data: "aGVsbG8=", media_type: "image/png", sha256: "not-a-hash")
      end.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/Invalid sha256/)
    end

    it "raises for a non-String sha256 instead of crashing on #match?" do
      error = expect do
        Riffer::Messages::User::FilePart.new(data: "aGVsbG8=", media_type: "image/png", sha256: 123)
      end.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/Invalid sha256/)
    end
  end

  describe ".from_url" do
    it "stores the url and detects media type from extension" do
      file = Riffer::Messages::User::FilePart.from_url("https://example.com/photo.jpg")

      expect(file.url).must_equal "https://example.com/photo.jpg"
      expect(file.media_type).must_equal "image/jpeg"
    end

    it "accepts explicit media_type" do
      file = Riffer::Messages::User::FilePart.from_url("https://example.com/file", media_type: "application/pdf")

      expect(file.media_type).must_equal "application/pdf"
    end

    it "accepts an explicit filename" do
      file = Riffer::Messages::User::FilePart.from_url("https://example.com/file", media_type: "application/pdf",
                                                                                   filename: "report.pdf",)

      expect(file.filename).must_equal "report.pdf"
    end

    it "raises when media type cannot be detected" do
      error = expect do
        Riffer::Messages::User::FilePart.from_url("https://example.com/file")
      end.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/Cannot detect media type/)
    end
  end

  describe ".from_hash" do
    it "passes through FilePart objects" do
      file = Riffer::Messages::User::FilePart.new(data: "aGVsbG8=", media_type: "image/png")
      result = Riffer::Messages::User::FilePart.from_hash(file)

      expect(result).must_equal file
    end

    it "converts url hash" do
      result = Riffer::Messages::User::FilePart.from_hash({ url: "https://example.com/photo.jpg",
                                                            media_type: "image/jpeg", })

      expect(result).must_be_instance_of Riffer::Messages::User::FilePart
      expect(result.url).must_equal "https://example.com/photo.jpg"
    end

    it "forwards filename for a url hash" do
      result = Riffer::Messages::User::FilePart.from_hash(
        { url: "https://example.com/file", media_type: "application/pdf", filename: "report.pdf" },
      )

      expect(result.filename).must_equal "report.pdf"
    end

    it "converts data hash" do
      result = Riffer::Messages::User::FilePart.from_hash({ data: "aGVsbG8=", media_type: "image/png" })

      expect(result).must_be_instance_of Riffer::Messages::User::FilePart
      expect(result.data).must_equal "aGVsbG8="
    end

    it "raises for a hash with neither url nor media_type" do
      error = expect do
        Riffer::Messages::User::FilePart.from_hash({ filename: "photo.png" })
      end.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/must include :url or :media_type/)
    end

    it "loads a hash with only metadata as a file without content" do
      sha256 = "a" * 64
      result = Riffer::Messages::User::FilePart.from_hash({ media_type: "application/pdf", filename: "report.pdf",
                                                            sha256: sha256, })

      expect(result.content?).must_equal false
      expect(result.media_type).must_equal "application/pdf"
      expect(result.filename).must_equal "report.pdf"
      expect(result.sha256).must_equal sha256
      expect(result.data).must_be_nil
      expect(result.url).must_be_nil
    end

    it "validates the media type and sha256 of a hash with only metadata" do
      expect do
        Riffer::Messages::User::FilePart.from_hash({ media_type: "video/mp4" })
      end.must_raise(Riffer::ArgumentError)
      expect do
        Riffer::Messages::User::FilePart.from_hash({ media_type: "image/png", sha256: "nope" })
      end.must_raise(Riffer::ArgumentError)
    end

    it "converts bytes hash" do
      raw = "raw bytes"
      result = Riffer::Messages::User::FilePart.from_hash({ bytes: raw, media_type: "text/plain", filename: "a.txt" })

      expect(result.data_bytes).must_be_same_as raw
      expect(result.filename).must_equal "a.txt"
    end

    it "raises for a bytes hash without media_type" do
      error = expect do
        Riffer::Messages::User::FilePart.from_hash({ bytes: "raw bytes" })
      end.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/must include :url or :media_type/)
    end

    it "keeps the bytes of a hash that also has a url" do
      result = Riffer::Messages::User::FilePart.from_hash({ bytes: "raw", url: "https://example.com/a.txt" })

      expect(result.data_bytes).must_equal "raw"
      expect(result.url).must_equal "https://example.com/a.txt"
    end

    it "rebuilds a bytes file with a url from its to_h as a url file" do
      file = Riffer::Messages::User::FilePart.new(bytes: "raw", url: "https://example.com/a.txt",
                                                  media_type: "text/plain",)
      reloaded = Riffer::Messages::User::FilePart.from_hash(file.to_h)

      expect(reloaded.url).must_equal "https://example.com/a.txt"
      expect(reloaded.inline_data?).must_equal false
    end

    it "raises for a non-String sha256 in a data hash instead of crashing on #match?" do
      error = expect do
        Riffer::Messages::User::FilePart.from_hash({ data: "aGVsbG8=", media_type: "image/png", sha256: 123 })
      end.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/Invalid sha256/)
    end

    it "raises for a non-String sha256 in a url hash instead of crashing on #match?" do
      error = expect do
        Riffer::Messages::User::FilePart.from_hash({ url: "https://example.com/file.pdf", media_type: "application/pdf",
                                                     sha256: 123, })
      end.must_raise(Riffer::ArgumentError)
      expect(error.message).must_match(/Invalid sha256/)
    end

    it "round-trips every attribute" do
      file = Riffer::Messages::User::FilePart.new(
        media_type: "image/png",
        data: "aGVsbG8=",
        filename: "a.png",
        url: "https://example.com/a.png",
        sha256: "a" * 64,
      )

      # bytes: can't be combined with data:, and to_h never persists it.
      assert_round_trips file, omitted: [:bytes]
    end

    it "round-trips a url: file" do
      file = Riffer::Messages::User::FilePart.new(url: "https://example.com/a.pdf", media_type: "application/pdf",
                                                  filename: "a.pdf", sha256: "a" * 64,)

      assert_round_trips file, omitted: %i[data bytes]
    end

    it "round-trips a data: file" do
      file = Riffer::Messages::User::FilePart.new(data: "aGVsbG8=", media_type: "image/png", filename: "a.png",
                                                  sha256: "a" * 64,)

      assert_round_trips file, omitted: %i[bytes url]
    end

    it "round-trips a bytes: file as a file without content" do
      file = Riffer::Messages::User::FilePart.new(bytes: "raw", media_type: "application/pdf", filename: "a.pdf",
                                                  sha256: "a" * 64,)

      assert_round_trips file, omitted: %i[data bytes url]
      expect(Riffer::Messages::User::FilePart.from_hash(file.to_h).content?).must_equal false
    end
  end

  describe "#content?" do
    it "is true for url, data and bytes files" do
      files = [
        Riffer::Messages::User::FilePart.from_url("https://example.com/a.pdf"),
        Riffer::Messages::User::FilePart.new(data: "aGVsbG8=", media_type: "image/png"),
        Riffer::Messages::User::FilePart.new(bytes: "hello", media_type: "text/plain"),
      ]

      expect(files.map(&:content?)).must_equal [true, true, true]
    end
  end

  describe "#with_bytes" do
    let(:loaded) do
      Riffer::Messages::User::FilePart.from_hash({ media_type: "application/pdf", filename: "a.pdf", sha256: "a" * 64 })
    end

    it "re-attaches bytes to a file loaded without content, keeping its metadata" do
      raw = "raw"
      restored = loaded.with_bytes(raw)

      expect(restored.content?).must_equal true
      expect(restored.data_bytes).must_be_same_as raw
      expect(restored.to_h).must_equal loaded.to_h
    end

    it "leaves the original file without content" do
      loaded.with_bytes("raw")

      expect(loaded.content?).must_equal false
    end

    it "keeps the url of a url file" do
      file = Riffer::Messages::User::FilePart.from_url("https://example.com/a.pdf").with_bytes("raw")

      expect(file.url).must_equal "https://example.com/a.pdf"
      expect(file.data_bytes).must_equal "raw"
    end
  end

  describe "#url?" do
    it "returns true when created from url" do
      file = Riffer::Messages::User::FilePart.new(url: "https://example.com/image.png", media_type: "image/png")

      expect(file.url?).must_equal true
    end

    it "returns false when created from data" do
      file = Riffer::Messages::User::FilePart.new(data: "aGVsbG8=", media_type: "image/png")

      expect(file.url?).must_equal false
    end
  end

  describe "#inline_data?" do
    it "returns true when created with data" do
      file = Riffer::Messages::User::FilePart.new(data: "aGVsbG8=", media_type: "image/png")

      expect(file.inline_data?).must_equal true
    end

    it "returns false for a url source that hasn't been downloaded" do
      file = Riffer::Messages::User::FilePart.from_url("https://example.com/image.png")

      expect(file.inline_data?).must_equal false
    end

    it "stays false for a url source after the resolver caches downloaded bytes" do
      file = Riffer::Messages::User::FilePart.from_url("https://example.com/image.png")
      file.cache_downloaded_data("aGVsbG8=")

      expect(file.inline_data?).must_equal false
      expect(file.data).must_equal "aGVsbG8="
    end
  end

  describe "#missing_data_for?" do
    let(:url_file) { Riffer::Messages::User::FilePart.from_url("https://example.com/a.pdf") }

    it "is true for a url file sent as base64 or bytes" do
      expect(url_file.missing_data_for?(:base64)).must_equal true
      expect(url_file.missing_data_for?(:bytes)).must_equal true
    end

    it "is false for a file sent as a url" do
      expect(url_file.missing_data_for?(:url)).must_equal false
    end

    it "is false once the file holds the data the delivery needs" do
      url_file.cache_downloaded_data("aGk=")

      expect(url_file.missing_data_for?(:base64)).must_equal false
      expect(url_file.missing_data_for?(:bytes)).must_equal false
    end

    it "is false for base64 once the file holds downloaded bytes" do
      url_file.cache_data_bytes("hi")

      expect(url_file.missing_data_for?(:base64)).must_equal false
      expect(url_file.data).must_equal Base64.strict_encode64("hi")
    end

    it "is false for inline data" do
      file = Riffer::Messages::User::FilePart.new(bytes: "hi", media_type: "text/plain")

      expect(file.missing_data_for?(:base64)).must_equal false
      expect(file.missing_data_for?(:bytes)).must_equal false
    end
  end

  describe "#image?" do
    it "returns true for image media types" do
      file = Riffer::Messages::User::FilePart.new(data: "aGVsbG8=", media_type: "image/jpeg")

      expect(file.image?).must_equal true
    end

    it "returns false for document media types" do
      file = Riffer::Messages::User::FilePart.new(data: "aGVsbG8=", media_type: "application/pdf")

      expect(file.image?).must_equal false
    end
  end

  describe "#document?" do
    it "returns true for document media types" do
      file = Riffer::Messages::User::FilePart.new(data: "aGVsbG8=", media_type: "application/pdf")

      expect(file.document?).must_equal true
    end

    it "returns false for image media types" do
      file = Riffer::Messages::User::FilePart.new(data: "aGVsbG8=", media_type: "image/png")

      expect(file.document?).must_equal false
    end
  end

  describe "#text?" do
    it "returns true for text media types" do
      file = Riffer::Messages::User::FilePart.new(data: "aGVsbG8=", media_type: "text/csv")

      expect(file.text?).must_equal true
    end

    it "returns false for other document media types" do
      file = Riffer::Messages::User::FilePart.new(data: "aGVsbG8=", media_type: "application/pdf")

      expect(file.text?).must_equal false
    end
  end

  describe "#extension" do
    it "returns the first extension registered for the media type" do
      file = Riffer::Messages::User::FilePart.new(data: "aGVsbG8=", media_type: "image/jpeg", filename: "photo.jpeg")

      expect(file.extension).must_equal ".jpg"
    end
  end

  describe "#to_h" do
    it "includes media_type and data" do
      file = Riffer::Messages::User::FilePart.new(data: "aGVsbG8=", media_type: "image/png")
      hash = file.to_h

      expect(hash[:media_type]).must_equal "image/png"
      expect(hash[:data]).must_equal "aGVsbG8="
    end

    it "includes url when present" do
      file = Riffer::Messages::User::FilePart.new(url: "https://example.com/image.png", media_type: "image/png")
      hash = file.to_h

      expect(hash[:url]).must_equal "https://example.com/image.png"
    end

    it "includes filename when present" do
      file = Riffer::Messages::User::FilePart.new(data: "aGVsbG8=", media_type: "image/png", filename: "photo.png")

      expect(file.to_h[:filename]).must_equal "photo.png"
    end

    it "omits data when source is url only" do
      file = Riffer::Messages::User::FilePart.new(url: "https://example.com/image.png", media_type: "image/png")

      expect(file.to_h.key?(:data)).must_equal false
    end

    it "omits url when source is data only" do
      file = Riffer::Messages::User::FilePart.new(data: "aGVsbG8=", media_type: "image/png")

      expect(file.to_h.key?(:url)).must_equal false
    end

    it "omits the content of a bytes source, raw or encoded" do
      file = Riffer::Messages::User::FilePart.new(bytes: "hello", media_type: "text/plain", filename: "a.txt",
                                                  sha256: Digest::SHA256.hexdigest("hello"),)
      file.data

      expect(file.to_h).must_equal(
        { media_type: "text/plain", filename: "a.txt", sha256: Digest::SHA256.hexdigest("hello") },
      )
    end

    it "omits filename when nil" do
      file = Riffer::Messages::User::FilePart.new(data: "aGVsbG8=", media_type: "image/png")

      expect(file.to_h.key?(:filename)).must_equal false
    end
  end

  describe "#data with url source" do
    it "returns nil for url-only parts" do
      file = Riffer::Messages::User::FilePart.from_url("https://example.com/image.png")

      expect(file.data).must_be_nil
    end

    it "returns data when both url and data are provided" do
      file = Riffer::Messages::User::FilePart.new(
        url: "https://example.com/image.png",
        data: "aGVsbG8=",
        media_type: "image/png",
      )

      expect(file.data).must_equal "aGVsbG8="
    end
  end

  describe "#data_bytes" do
    it "decodes the base64 data" do
      file = Riffer::Messages::User::FilePart.new(data: Base64.strict_encode64("hello"), media_type: "text/plain")

      expect(file.data_bytes).must_equal "hello"
    end

    it "returns nil for a url source that hasn't been downloaded" do
      file = Riffer::Messages::User::FilePart.from_url("https://example.com/image.png")

      expect(file.data_bytes).must_be_nil
    end

    it "decodes only once, reusing the memoized value on later calls" do
      file = Riffer::Messages::User::FilePart.new(data: Base64.strict_encode64("hello"), media_type: "text/plain")

      first = file.data_bytes
      second = file.data_bytes

      expect(second).must_be_same_as first
    end

    it "uses bytes cached by cache_data_bytes without decoding" do
      file = Riffer::Messages::User::FilePart.from_url("https://example.com/image.png")
      raw = "raw bytes"
      file.cache_data_bytes(raw)

      expect(file.data_bytes).must_be_same_as raw
    end

    it "decodes line-wrapped Base64.encode64 output" do
      file = Riffer::Messages::User::FilePart.new(data: Base64.encode64("hello" * 20), media_type: "text/plain")

      expect(file.data_bytes).must_equal "hello" * 20
    end

    it "raises Riffer::FileEncodingError instead of silently truncating data with embedded padding" do
      # Lenient Base64.decode64 stops at the first `=`, hiding the appended
      # payload from anything that hashes the result.
      smuggled = Base64.strict_encode64("hello world") + Base64.strict_encode64("second payload")
      file = Riffer::Messages::User::FilePart.new(data: smuggled, media_type: "text/plain")

      expect(Base64.decode64(smuggled)).must_equal "hello world"
      expect { file.data_bytes }.must_raise Riffer::FileEncodingError
    end

    it "raises Riffer::FileEncodingError for data that isn't base64 at all" do
      file = Riffer::Messages::User::FilePart.new(data: "not base64!!!", media_type: "text/plain")

      expect { file.data_bytes }.must_raise Riffer::FileEncodingError
    end
  end

  describe "a bytes source" do
    it "returns the given String from data_bytes without copying it" do
      raw = "hello"
      file = Riffer::Messages::User::FilePart.new(bytes: raw, media_type: "text/plain")

      expect(file.data_bytes).must_be_same_as raw
    end

    it "accepts sha256" do
      sha256 = Digest::SHA256.hexdigest("hello")
      file = Riffer::Messages::User::FilePart.new(bytes: "hello", media_type: "text/plain", sha256: sha256)

      expect(file.sha256).must_equal sha256
    end

    it "base64-encodes data lazily" do
      file = Riffer::Messages::User::FilePart.new(bytes: "hello", media_type: "text/plain")

      expect(file.instance_variable_get(:@encoded_bytes)).must_be_nil
      expect(file.data).must_equal Base64.strict_encode64("hello")
    end

    it "encodes only once, reusing the memoized value on later calls" do
      file = Riffer::Messages::User::FilePart.new(bytes: "hello", media_type: "text/plain")

      first = file.data
      second = file.data

      expect(second).must_be_same_as first
    end

    it "is inline data and not a url" do
      file = Riffer::Messages::User::FilePart.new(bytes: "hello", media_type: "text/plain")

      expect(file.inline_data?).must_equal true
      expect(file.url?).must_equal false
    end
  end

  describe "MEDIA_TYPES" do
    it "includes jpeg extensions" do
      expect(Riffer::Messages::User::FilePart::MEDIA_TYPES[".jpg"]).must_equal "image/jpeg"
      expect(Riffer::Messages::User::FilePart::MEDIA_TYPES[".jpeg"]).must_equal "image/jpeg"
    end

    it "includes png" do
      expect(Riffer::Messages::User::FilePart::MEDIA_TYPES[".png"]).must_equal "image/png"
    end

    it "includes pdf" do
      expect(Riffer::Messages::User::FilePart::MEDIA_TYPES[".pdf"]).must_equal "application/pdf"
    end
  end
end
