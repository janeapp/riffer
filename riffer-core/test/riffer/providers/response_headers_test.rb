# frozen_string_literal: true

require "test_helper"
require "delegate"
require "json"
require "socket"

module UpstreamMetadata
  private

  def provider_metadata_from_headers(headers, request:)
    { "upstream" => headers["X-UPSTREAM"] }.compact
  end
end

class UpstreamAnthropic < Riffer::Providers::Anthropic
  include UpstreamMetadata
end

class UpstreamOpenAI < Riffer::Providers::OpenAI
  include UpstreamMetadata
end

class UpstreamOpenRouter < Riffer::Providers::OpenRouter
  include UpstreamMetadata
end

class UpstreamGemini < Riffer::Providers::Gemini
  include UpstreamMetadata
end

describe "provider metadata from response headers" do
  def sse(events) = events.map { |event| "data: #{event.is_a?(String) ? event : event.to_json}\n\n" }.join

  def respond(body, status: 200, upstream: "a")
    { status: status, headers: { "x-upstream" => upstream }, body: body }
  end

  def drain(stream)
    events = []
    error = nil
    begin
      stream.each { |event| events << event }
    rescue Riffer::Error, Faraday::Error => e
      error = e
    end
    [events, error]
  end

  def metadata(events)
    events.grep(Riffer::StreamEvents::ProviderMetadataDone).map(&:provider_metadata)
  end

  def serve_dropped(chunk)
    server = TCPServer.new("127.0.0.1", 0)
    thread = Thread.new do
      socket = server.accept
      length = 0
      while (line = socket.gets) && line != "\r\n"
        length = line.split(":").last.to_i if line.downcase.start_with?("content-length:")
      end
      socket.read(length)
      socket.write("HTTP/1.1 200 OK\r\nX-Upstream: a\r\nTransfer-Encoding: chunked\r\n\r\n")
      socket.write("#{chunk.bytesize.to_s(16)}\r\n#{chunk}\r\n")
      socket.close
    end
    # WebMock reads a whole real response before Faraday sees any of it.
    WebMock.disable!
    yield "http://127.0.0.1:#{server.addr[1]}"
  ensure
    WebMock.enable!
    thread&.join(1)
    server&.close
  end

  {
    "Anthropic" => {
      provider: UpstreamAnthropic,
      model: "claude-haiku-4-5",
      generate: { content: [{ type: "text", text: "hi" }], stop_reason: "end_turn" },
      partial: [
        { type: "message_start", message: { id: "msg_1", content: [] } },
        { type: "content_block_start", index: 0, content_block: { type: "text", text: "" } },
        { type: "content_block_delta", index: 0, delta: { type: "text_delta", text: "hi" } },
      ],
      terminal: { type: "message_stop" },
      error: { type: "error", error: { type: "overloaded_error", message: "busy" } },
    },
    "OpenAI" => {
      provider: UpstreamOpenAI,
      model: "gpt-5-mini",
      generate: { status: "completed", output: [{ type: "message", content: [{ type: "output_text", text: "hi" }] }] },
      partial: [{ type: "response.output_text.delta", delta: "hi" }],
      terminal: { type: "response.completed" },
      error: { type: "error", code: "server_error", message: "busy" },
    },
  }.each do |name, wire|
    describe name do
      let(:provider) { wire[:provider].new(api_key: "k") }
      let(:url) { %r{\Ahttps://api\.(anthropic|openai)\.com/} }

      def generate(wire, provider) = provider.generate_text(prompt: "Hi", model: wire[:model])
      def stream(wire, provider) = provider.stream_text(prompt: "Hi", model: wire[:model])

      it "puts the header value on a generated message" do
        stub_request(:post, url).to_return(respond(wire[:generate].to_json))

        expect(generate(wire, provider).provider_metadata).must_equal({ "upstream" => "a" })
      end

      it "streams the header value before any content" do
        stub_request(:post, url).to_return(respond(sse([*wire[:partial], wire[:terminal]])))
        events = stream(wire, provider).to_a

        expect(events.first.provider_metadata).must_equal({ "upstream" => "a" })
        expect(metadata(events).length).must_equal 1
      end

      it "exposes the headers of a failed generate on the error" do
        stub_request(:post, url).to_return(respond("{}", status: 429))
        error = expect { generate(wire, provider) }.must_raise Riffer::APIError

        expect(error.headers["X-Upstream"]).must_equal "a"
      end

      it "exposes the headers of a failed stream on the error" do
        stub_request(:post, url).to_return(respond("{}", status: 429))
        events, error = drain(stream(wire, provider))

        expect(events).must_be_empty
        expect(error.headers["X-Upstream"]).must_equal "a"
      end

      it "delivers the header value before an error event" do
        stub_request(:post, url).to_return(respond(sse([*wire[:partial], wire[:error]])))
        events, error = drain(stream(wire, provider))

        expect(metadata(events)).must_equal [{ "upstream" => "a" }]
        expect(error).must_be_kind_of Riffer::APIError
      end

      it "delivers the header value before IncompleteStreamError" do
        stub_request(:post, url).to_return(respond(sse(wire[:partial])))
        events, error = drain(stream(wire, provider))

        expect(metadata(events)).must_equal [{ "upstream" => "a" }]
        expect(error).must_be_kind_of Riffer::IncompleteStreamError
      end

      it "delivers the header value before a dropped connection" do
        serve_dropped(sse(wire[:partial])) do |base_url|
          events, error = drain(stream(wire, wire[:provider].new(api_key: "k", base_url: base_url)))

          expect(metadata(events)).must_equal [{ "upstream" => "a" }]
          expect(events.grep(Riffer::StreamEvents::TextDelta).map(&:content)).must_equal ["hi"]
          expect(error).must_be_kind_of Faraday::Error
        end
      end

      it "gives each of two interleaved streams its own headers and keeps none" do
        body = sse([*wire[:partial], wire[:terminal]])
        stub_request(:post, url).to_return(respond(body, upstream: "one"), respond(body, upstream: "two"))
        before = provider.instance_variables
        streams = Array.new(2) { stream(wire, provider) }
        firsts = streams.map(&:next)
        rest = [[], []]
        2.times { streams.each_with_index { |s, i| rest[i] << s.next } }

        expect(firsts.map(&:provider_metadata)).must_equal [{ "upstream" => "one" }, { "upstream" => "two" }]
        expect(metadata(rest.flatten)).must_be_empty
        expect(provider.instance_variables - before - [:@client]).must_be_empty
      end
    end
  end

  describe "OpenRouter" do
    let(:provider) { UpstreamOpenRouter.new(api_key: "k") }
    let(:url) { %r{\Ahttps://openrouter\.ai/} }
    let(:chunk) { { choices: [{ delta: { content: "hi" }, finish_reason: "stop" }] } }

    it "puts the header value on a generated message" do
      body = { choices: [{ message: { content: "hi" }, finish_reason: "stop" }] }
      stub_request(:post, url).to_return(respond(body.to_json))
      message = provider.generate_text(prompt: "Hi", model: "openai/gpt-5-mini")

      expect(message.provider_metadata).must_equal({ "upstream" => "a" })
    end

    it "streams the header value" do
      stub_request(:post, url).to_return(respond(sse([chunk, "[DONE]"])))
      events = provider.stream_text(prompt: "Hi", model: "openai/gpt-5-mini").to_a

      expect(metadata(events)).must_equal [{ "upstream" => "a" }]
    end

    it "delivers the header value before an error chunk" do
      stub_request(:post, url).to_return(respond(sse([{ error: { code: 502, message: "no" } }])))
      events, error = drain(provider.stream_text(prompt: "Hi", model: "openai/gpt-5-mini"))

      expect(metadata(events)).must_equal [{ "upstream" => "a" }]
      expect(error).must_be_kind_of Riffer::APIError
    end
  end

  describe "Gemini" do
    let(:provider) { UpstreamGemini.new(api_key: "k") }
    let(:url) { %r{\Ahttps://generativelanguage\.googleapis\.com/} }
    let(:body) { { candidates: [{ content: { parts: [{ text: "hi" }] }, finishReason: "STOP" }] } }

    it "puts the header value on a generated message" do
      stub_request(:post, url).to_return(respond(body.to_json))
      message = provider.generate_text(prompt: "Hi", model: "gemini-3.5-flash-lite")

      expect(message.provider_metadata).must_equal({ "upstream" => "a" })
    end

    it "streams the header value" do
      stub_request(:post, url).to_return(respond(sse([body])))
      events = provider.stream_text(prompt: "Hi", model: "gemini-3.5-flash-lite").to_a

      expect(metadata(events)).must_equal [{ "upstream" => "a" }]
    end
  end

  describe "a paused turn" do
    let(:provider) { UpstreamAnthropic.new(api_key: "k") }
    let(:paused) { { content: [], stop_reason: "pause_turn" }.to_json }
    let(:ended) { { content: [], stop_reason: "end_turn" }.to_json }

    it "keeps the later response's value" do
      stub_request(:post, /anthropic/).to_return(respond(paused, upstream: "one"), respond(ended, upstream: "two"))
      message = provider.generate_text(prompt: "Hi", model: "claude-haiku-4-5")

      expect(message.provider_metadata).must_equal({ "upstream" => "two" })
    end
  end

  describe "a paused streamed turn" do
    let(:provider) { UpstreamAnthropic.new(api_key: "k") }

    def turn(text, stop_reason)
      sse([
            { type: "message_start", message: { id: "msg_1", content: [] } },
            { type: "content_block_start", index: 0, content_block: { type: "text", text: "" } },
            { type: "content_block_delta", index: 0, delta: { type: "text_delta", text: text } },
            { type: "content_block_stop", index: 0 },
            { type: "message_delta", delta: { stop_reason: stop_reason } },
            { type: "message_stop" },
          ])
    end

    it "delivers each response's value before its content" do
      stub_request(:post, /anthropic/).to_return(
        respond(turn("a", "pause_turn"), upstream: "one"), respond(turn("b", "end_turn"), upstream: "two"),
      )
      seen = provider.stream_text(prompt: "Hi", model: "claude-haiku-4-5").filter_map do |event|
        case event
        when Riffer::StreamEvents::ProviderMetadataDone then event.provider_metadata["upstream"]
        when Riffer::StreamEvents::TextDelta then event.content
        end
      end

      expect(seen).must_equal %w[one a two b]
    end
  end

  describe "a hook that requires a header the failed response lacks" do
    let(:provider) do
      Class.new(Riffer::Providers::Anthropic) do
        private

        def provider_metadata_from_headers(headers, request:) = { "upstream" => headers.fetch("x-upstream") }
      end.new(api_key: "k")
    end

    before { stub_request(:post, /anthropic/).to_return(status: 502, body: "bad gateway") }

    it "leaves the APIError of a failed generate" do
      error = expect { provider.generate_text(prompt: "Hi", model: "claude-haiku-4-5") }.must_raise Riffer::APIError

      expect(error.status).must_equal 502
    end

    it "leaves the APIError of a failed stream" do
      error = expect { provider.stream_text(prompt: "Hi", model: "claude-haiku-4-5").to_a }.must_raise Riffer::APIError

      expect(error.status).must_equal 502
    end
  end

  describe "merging with extract_provider_metadata" do
    let(:provider_class) do
      Class.new(UpstreamAnthropic) do
        private

        def extract_provider_metadata(_response, _params, request:) = { "upstream" => "body", "extra" => "1" }
      end
    end

    it "lets extract_provider_metadata win on a shared key" do
      stub_request(:post, /anthropic/).to_return(respond({ content: [] }.to_json))
      message = provider_class.new(api_key: "k").generate_text(prompt: "Hi", model: "claude-haiku-4-5")

      expect(message.provider_metadata).must_equal({ "upstream" => "body", "extra" => "1" })
    end
  end

  describe "configured clients" do
    let(:response) { { content: [] } }
    let(:inner) { Riffer::Providers::Anthropic::Client.new(api_key: "k") }

    def generate(client)
      UpstreamAnthropic.new(client: client).generate_text(prompt: "Hi", model: "claude-haiku-4-5")
    end

    def stream(client)
      metadata(UpstreamAnthropic.new(client: client).stream_text(prompt: "Hi", model: "claude-haiku-4-5"))
    end

    def expect_headers_through(client)
      stub_request(:post, /anthropic/).
        to_return(respond(response.to_json), respond(sse([{ type: "message_stop" }]), upstream: "b"))

      expect(generate(client).provider_metadata).must_equal({ "upstream" => "a" })
      expect(stream(client)).must_equal [{ "upstream" => "b" }]
    end

    it "calls a client that yields no headers" do
      body = response
      chunk = sse([{ type: "message_stop" }])
      client = Object.new
      client.define_singleton_method(:post) { |_path, _body| body }
      client.define_singleton_method(:post_stream) { |_path, _body, &block| block.call(chunk) }

      expect(generate(client).provider_metadata).must_equal({})
      expect(stream(client)).must_be_empty
    end

    it "reads the headers through a delegator" do
      expect_headers_through(SimpleDelegator.new(inner))
    end

    it "reads the headers through a wrapper that forwards the block" do
      wrapper = Class.new do
        def initialize(inner) = @inner = inner

        def post(path, body, &) = @inner.post(path, body, &)

        def post_stream(path, body, &) = @inner.post_stream(path, body, &)
      end

      expect_headers_through(wrapper.new(inner))
    end

    it "reads the headers through a BasicObject proxy" do
      proxy = Class.new(BasicObject) do
        def initialize(inner) = @inner = inner

        def respond_to_missing?(...) = true

        def method_missing(name, *args, &) = @inner.public_send(name, *args, &)
      end

      expect_headers_through(proxy.new(inner))
    end
  end

  describe "a streamed agent run" do
    before { Riffer::Providers::Repository.register(:upstream_anthropic) { UpstreamAnthropic } }

    after do
      Riffer::Providers::Repository.unregister(:upstream_anthropic)
      Riffer.config.anthropic.api_key = nil
    end

    let(:agent_class) do
      Class.new(Riffer::Agent) { model "upstream_anthropic/claude-haiku-4-5" }
    end

    it "puts the header value on the assistant message" do
      Riffer.config.anthropic.api_key = "k"
      events = [
        { type: "message_start", message: { id: "msg_1", content: [] } },
        { type: "message_delta", delta: { stop_reason: "end_turn" } },
        { type: "message_stop" },
      ]
      stub_request(:post, /anthropic/).to_return(respond(sse(events)))
      agent = agent_class.new
      agent.stream("Hi").to_a
      message = agent.session.messages.grep(Riffer::Messages::Assistant).last

      expect(message.provider_metadata).must_equal({ "upstream" => "a" })
    end
  end

  describe "tracing" do
    before do
      skip "opentelemetry-sdk not available" unless OTEL_SDK_AVAILABLE
      @exporter = install_in_memory_tracer_provider
    end

    after { reset_riffer_config! }

    it "leaves headers off the span of a failed call" do
      stub_request(:post, /anthropic/).to_return(respond("{}", status: 429, upstream: "s3cret"))
      provider = UpstreamAnthropic.new(api_key: "k")

      expect { provider.generate_text(prompt: "Hi", model: "claude-haiku-4-5") }.must_raise Riffer::APIError
      span = @exporter.finished_spans.first
      recorded = [span.attributes, span.status.description, span.events&.map(&:attributes)].inspect

      expect(recorded).wont_include "s3cret"
    end
  end
end
