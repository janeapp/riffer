# frozen_string_literal: true

require "test_helper"
require "delegate"
require "json"
require "socket"

module UpstreamMetadata
  private

  def provider_metadata(headers) = { "upstream" => headers["X-UPSTREAM"] }.compact
end

class UpstreamAnthropicClient < Riffer::Providers::Anthropic::Client
  include UpstreamMetadata
end

class UpstreamOpenAIClient < Riffer::Providers::OpenAI::Client
  include UpstreamMetadata
end

class UpstreamGeminiClient < Riffer::Providers::Gemini::Client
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
      provider: Riffer::Providers::Anthropic,
      client: UpstreamAnthropicClient,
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
      provider: Riffer::Providers::OpenAI,
      client: UpstreamOpenAIClient,
      model: "gpt-5-mini",
      generate: { status: "completed", output: [{ type: "message", content: [{ type: "output_text", text: "hi" }] }] },
      partial: [{ type: "response.output_text.delta", delta: "hi" }],
      terminal: { type: "response.completed" },
      error: { type: "error", code: "server_error", message: "busy" },
    },
  }.each do |name, wire|
    describe name do
      let(:provider) { wire[:provider].new(client: wire[:client].new(api_key: "k")) }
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
          client = wire[:client].new(api_key: "k", base_url: base_url)
          events, error = drain(stream(wire, wire[:provider].new(client: client)))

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
        expect(provider.instance_variables).must_equal before
      end
    end
  end

  describe "OpenRouter" do
    let(:provider) do
      client = UpstreamOpenAIClient.new(api_key: "k", base_url: Riffer::Providers::OpenRouter::BASE_URL)
      Riffer::Providers::OpenRouter.new(client: client)
    end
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
    let(:provider) { Riffer::Providers::Gemini.new(client: UpstreamGeminiClient.new(api_key: "k")) }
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
    let(:provider) do
      client_class = Class.new(Riffer::Providers::Anthropic::Client) do
        private

        def provider_metadata(headers) = { "upstream" => headers["x-upstream"], "cache" => headers["x-cache"] }.compact
      end
      Riffer::Providers::Anthropic.new(client: client_class.new(api_key: "k"))
    end
    let(:paused) { { content: [], stop_reason: "pause_turn" }.to_json }
    let(:ended) { { content: [], stop_reason: "end_turn" }.to_json }

    it "merges the responses' values, the later one winning on a shared key" do
      stub_request(:post, /anthropic/).to_return(
        { headers: { "x-upstream" => "one", "x-cache" => "hit" }, body: paused }, respond(ended, upstream: "two"),
      )
      message = provider.generate_text(prompt: "Hi", model: "claude-haiku-4-5")

      expect(message.provider_metadata).must_equal({ "upstream" => "two", "cache" => "hit" })
    end
  end

  describe "a paused streamed turn" do
    let(:provider) { Riffer::Providers::Anthropic.new(client: UpstreamAnthropicClient.new(api_key: "k")) }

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
      client_class = Class.new(Riffer::Providers::Anthropic::Client) do
        private

        def provider_metadata(headers) = { "upstream" => headers.fetch("x-upstream") }
      end
      Riffer::Providers::Anthropic.new(client: client_class.new(api_key: "k"))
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
      Class.new(Riffer::Providers::Anthropic) do
        private

        def extract_provider_metadata(_response, _params, request:) = { "upstream" => "body", "extra" => "1" }
      end
    end

    it "lets extract_provider_metadata win on a shared key" do
      stub_request(:post, /anthropic/).to_return(respond({ content: [] }.to_json))
      provider = provider_class.new(client: UpstreamAnthropicClient.new(api_key: "k"))
      message = provider.generate_text(prompt: "Hi", model: "claude-haiku-4-5")

      expect(message.provider_metadata).must_equal({ "upstream" => "body", "extra" => "1" })
    end
  end

  describe "an API field named like the metadata" do
    it "is not taken for the client's" do
      stub_request(:post, /anthropic/).to_return(respond({ content: [], provider_metadata: { a: { b: 1 } } }.to_json))
      message = Riffer::Providers::Anthropic.new(api_key: "k").generate_text(prompt: "Hi", model: "claude-haiku-4-5")

      expect(message.provider_metadata).must_equal({})
    end
  end

  describe "configured clients" do
    let(:events) { sse([{ type: "message_stop" }]) }

    def generate(client)
      Riffer::Providers::Anthropic.new(client: client).generate_text(prompt: "Hi", model: "claude-haiku-4-5")
    end

    def stream(client)
      metadata(Riffer::Providers::Anthropic.new(client: client).stream_text(prompt: "Hi", model: "claude-haiku-4-5"))
    end

    it "work without metadata" do
      chunk = events
      client = Object.new
      client.define_singleton_method(:post) { |_path, _body| { content: [] } }
      client.define_singleton_method(:post_stream) { |_path, _body, &block| block.call(chunk) }

      expect(generate(client).provider_metadata).must_equal({})
      expect(stream(client)).must_be_empty
    end

    it "can report metadata without building on riffer's client" do
      chunk = events
      client = Object.new
      client.define_singleton_method(:post) do |_path, _body|
        { content: [], riffer_provider_metadata: { "upstream" => "own" } }
      end
      client.define_singleton_method(:post_stream) { |_path, _body, &block| block.call(chunk, { "upstream" => "own" }) }

      expect(generate(client).provider_metadata).must_equal({ "upstream" => "own" })
      expect(stream(client)).must_equal [{ "upstream" => "own" }]
    end

    it "keep the metadata of a riffer client they delegate to" do
      stub_request(:post, /anthropic/).to_return(respond({ content: [] }.to_json), respond(events, upstream: "b"))
      client = SimpleDelegator.new(UpstreamAnthropicClient.new(api_key: "k"))

      expect(generate(client).provider_metadata).must_equal({ "upstream" => "a" })
      expect(stream(client)).must_equal [{ "upstream" => "b" }]
    end
  end

  describe "a streamed agent run" do
    before { Riffer.config.anthropic.client = UpstreamAnthropicClient.new(api_key: "k") }

    after { Riffer.config.anthropic.client = nil }

    let(:agent_class) do
      Class.new(Riffer::Agent) { model "anthropic/claude-haiku-4-5" }
    end

    it "puts the header value on the assistant message" do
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
      provider = Riffer::Providers::Anthropic.new(client: UpstreamAnthropicClient.new(api_key: "k"))

      expect { provider.generate_text(prompt: "Hi", model: "claude-haiku-4-5") }.must_raise Riffer::APIError
      span = @exporter.finished_spans.first
      recorded = [span.attributes, span.status.description, span.events&.map(&:attributes)].inspect

      expect(recorded).wont_include "s3cret"
    end
  end
end
