# frozen_string_literal: true

require "test_helper"
require "stringio"
require "zlib"

describe Riffer::HTTP::JSONBody do
  let(:large) { "QUJD" * 20_000 }
  let(:params) do
    {
      system: "h\u00e9llo \u20ac \u6f22",
      messages: [{ content: ["\u00fc\u20ac", large, { data: large, n: 1, ok: nil }] }, [large]],
      tail: "\u6f22",
    }
  end

  def build(params) = Riffer::HTTP::JSONBody.build(params)

  def drain(body, length, buffer = nil)
    out = "".b
    while (chunk = body.read(length, buffer))
      out << chunk
    end
    out
  end

  describe ".build" do
    it "serializes to the bytes of to_json" do
      body = build(params)

      expect(body.read.b).must_equal params.to_json.b
      expect(body.size).must_equal params.to_json.bytesize
    end

    it "streams a data URI's data" do
      uri = Riffer::HTTP::DataURI.new(media_type: "image/png", data: large)
      params = { url: uri, also: [uri] }

      expect(build(params).read).must_equal params.to_json
    end

    it "returns nil when no string is large enough" do
      expect(build({ data: "A" * 65_535 })).must_be_nil
    end

    {
      "line-wrapped base64" => "#{'A' * 76}\n" * 1000,
      "a quote" => "#{'A' * 70_000}\"",
      "a backslash" => "#{'A' * 70_000}\\",
      "non-ASCII text" => "\u00e9" * 70_000,
      "UTF-16 text" => ("A" * 70_000).encode(Encoding::UTF_16LE),
    }.each do |label, string|
      it "leaves a large string with #{label} to the encoder" do
        uri = Riffer::HTTP::DataURI.new(media_type: "text/plain", data: string)

        expect(build({ text: string })).must_be_nil
        expect(build({ text: string, more: large }).read.b).must_equal({ text: string, more: large }.to_json.b)
        next if string.encoding == Encoding::UTF_16LE

        expect(build({ url: uri, more: large }).read.b).must_equal({ url: uri, more: large }.to_json.b)
      end
    end
  end

  describe "#read" do
    it "reads in chunks smaller than a multibyte character" do
      body = build(params)

      expect(drain(body, 1)).must_equal params.to_json.b
    end

    it "fills a reused buffer" do
      body = build(params)

      expect(drain(body, 7, +"\u00e9")).must_equal params.to_json.b
    end

    it "works with IO.copy_stream" do
      io = StringIO.new("".b)
      IO.copy_stream(build(params), io)

      expect(io.string).must_equal params.to_json.b
    end

    it "returns the remaining bytes without a length, then an empty string" do
      body = build(params)
      body.read(10)

      expect(body.read.b).must_equal params.to_json.byteslice(10..).b
      expect(body.read).must_equal ""
    end

    it "returns nil at the end when given a length" do
      body = build(params)
      body.read
      buffer = +"stale"

      expect(body.read(10, buffer)).must_be_nil
      expect(buffer).must_equal ""
    end
  end

  describe "#rewind" do
    it "starts over" do
      body = build(params)
      body.read(100_000)
      body.rewind

      expect(body.read).must_equal params.to_json
    end
  end

  describe "with an encoder that merges Symbol and String keys" do
    let(:merging_hash) do
      Class.new(Hash) do
        def transform_values(&) = self.class[super]

        def to_json(*) = transform_keys(&:to_s).to_json(*)
      end
    end

    it "leaves out a large string the encoder drops" do
      params = merging_hash[{ note: large, "note" => "small" }]

      expect(build(params).read).must_equal '{"note":"small"}'
    end

    it "follows large strings the encoder reorders" do
      other = "REVG" * 20_000
      params = merging_hash[{ note: "small", file: large, "note" => other }]

      expect(build(params).read).must_equal %({"note":"#{other}","file":"#{large}"})
    end
  end

  describe "#to_s" do
    it "returns the whole JSON without moving the read position" do
      body = build(params)
      body.read(10)

      expect(body.to_s).must_equal params.to_json
      expect(body.read.b).must_equal params.to_json.byteslice(10..).b
    end

    it "is what Zlib::GzipWriter#write sends" do
      io = StringIO.new("".b)
      gzip = Zlib::GzipWriter.new(io)
      gzip.write(build(params))
      gzip.close

      expect(Zlib.gunzip(io.string).b).must_equal params.to_json.b
    end
  end

  describe Riffer::HTTP::JSONBody::FreshReader do
    it "gives a second attempt its own position while the first is still reading" do
      body = build(params)
      middleware = Riffer::HTTP::JSONBody::FreshReader.new(nil)
      attempts = Array.new(2) { Faraday::Env.from(body: body, request_headers: {}) }

      middleware.on_request(attempts[0])
      head = attempts[0].body.read(10)
      middleware.on_request(attempts[1])
      second = attempts[1].body.read.b
      first = head + attempts[0].body.read.b

      expect([first, second]).must_equal [params.to_json.b] * 2
    end

    it "sets the content-length of a streamed body only" do
      middleware = Riffer::HTTP::JSONBody::FreshReader.new(nil)
      streamed = Faraday::Env.from(body: build(params), request_headers: {})
      replaced = Faraday::Env.from(body: "gzipped", request_headers: {})

      [streamed, replaced].each { |env| middleware.on_request(env) }

      expect(streamed.request_headers["content-length"]).must_equal params.to_json.bytesize.to_s
      expect(replaced.request_headers.key?("content-length")).must_equal false
    end
  end

  describe "#inspect" do
    it "shows the size and no content" do
      body = build(params)

      expect(body.inspect).must_equal "#<Riffer::HTTP::JSONBody size=#{body.size}>"
    end
  end
end
