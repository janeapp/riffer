# frozen_string_literal: true

require "test_helper"

describe Riffer::HTTP::Client do
  let(:client_class) do
    Class.new(Riffer::HTTP::Client) do
      private

      def url_for(path) = "https://api.example.test/#{path}"

      def headers = { "x-api-key" => "secret" }

      def error_label = "Example"
    end
  end
  let(:client) { client_class.new }
  let(:url) { "https://api.example.test/v1/messages" }

  # Re-runs the adapter the way faraday-retry does, restoring the request body
  # the first run replaced with the response body.
  let(:repeat_middleware) do
    Class.new(Faraday::Middleware) do
      def call(env)
        request_body = env.body
        response = @app.call(env)
        return response unless repeat?(response)

        env.body = request_body
        @app.call(env)
      end

      def repeat?(_response) = true
    end
  end

  # Mimics httpx: on_data gets two arguments, the second being the chunk size.
  let(:two_arg_adapter) do
    Class.new(Faraday::Adapter) do
      def call(env)
        super
        env.request.on_data.call("data: a\n\n", 9)
        env.request.on_data.call("data: b\n\n", 9)
        save_response(env, env.request_headers["x-status"].to_i, "")
        @app.call(env)
      end
    end
  end

  # Writes each attempt's body the way net_http does.
  let(:copy_adapter) do
    Class.new(Faraday::Adapter) do
      def initialize(app, attempts, cut: nil)
        super(app)
        @attempts = attempts
        @cut = cut
      end

      def call(env)
        super
        io = StringIO.new("".b)
        cut = @cut if @attempts.empty?
        env.body.respond_to?(:read) ? IO.copy_stream(env.body, io, cut) : io.write(env.body)
        @attempts << { body: io.string, reader: env.body.respond_to?(:read), headers: env.request_headers.dup }
        raise Faraday::ConnectionFailed, "dropped" if cut

        save_response(env, 200, "{}")
        @app.call(env)
      end
    end
  end

  let(:retry_dropped_middleware) do
    Class.new(Faraday::Middleware) do
      def call(env)
        request_body = env.body
        begin
          @app.call(env)
        rescue Faraday::ConnectionFailed
          env.body = request_body
          @app.call(env)
        end
      end
    end
  end

  describe "#initialize" do
    it "applies the default timeouts" do
      options = client.instance_variable_get(:@connection).options

      expect(options.open_timeout).must_equal 10
      expect(options.read_timeout).must_equal 600
    end

    it "sends requests through a custom connection and keeps its headers" do
      stub = stub_request(:post, url).
        with(headers: { "anthropic-beta" => "beta-1", "x-api-key" => "secret" }).
        to_return(status: 200, body: "{}")
      connection = Faraday.new(headers: { "anthropic-beta" => "beta-1" })
      client_class.new(connection: connection).post("v1/messages", {})

      assert_requested stub
      expect(connection.headers.key?("x-api-key")).must_equal false
    end

    it "sends the passed headers on every request" do
      stub = stub_request(:post, url).
        with(headers: { "x-team" => "search", "x-api-key" => "secret" }).
        to_return(status: 200, body: "{}")
      client = client_class.new(headers: { "x-team" => "search" })
      2.times { client.post("v1/messages", {}) }

      assert_requested stub, times: 2
    end

    it "lets a passed header replace a subclass header whatever its casing" do
      stub_request(:post, url).to_return(status: 200, body: "{}")
      client_class.new(headers: { "X-Api-Key" => "override" }).post("v1/messages", {})

      assert_requested(:post, url) { |req| req.headers.slice("X-Api-Key") == { "X-Api-Key" => "override" } }
    end

    it "lets a connection header replace a subclass header" do
      stub = stub_request(:post, url).
        with(headers: { "x-api-key" => "from-connection" }).
        to_return(status: 200, body: "{}")
      connection = Faraday.new(headers: { "x-api-key" => "from-connection" })
      client_class.new(connection: connection).post("v1/messages", {})

      assert_requested stub
    end

    it "keeps the content and stream headers its own" do
      expected = {
        "Content-Type" => "application/json",
        "Accept" => "text/event-stream",
        "Accept-Encoding" => "identity",
      }
      stub = stub_request(:post, url).with(headers: expected).to_return(status: 200, body: "")
      passed = { "content-type" => "text/plain", "accept" => "application/json", "accept-encoding" => "gzip" }
      client_class.new(headers: passed).post_stream("v1/messages", {}) { |_chunk| nil }

      assert_requested stub
    end
  end

  describe "#post" do
    it "sends the subclass headers and a JSON body" do
      stub = stub_request(:post, url).
        with(headers: { "x-api-key" => "secret", "Content-Type" => "application/json" }, body: '{"model":"m"}').
        to_return(status: 200, body: "{}")
      client.post("v1/messages", { model: "m" })

      assert_requested stub
    end

    it "returns the parsed body with symbol keys" do
      stub_request(:post, url).to_return(status: 200, body: '{"content":[{"type":"text"}]}')

      expect(client.post("v1/messages", {})).must_equal({ content: [{ type: "text" }] })
    end

    it "raises Riffer::APIError with the status and raw body on a failing status" do
      body = '{"error":{"message":"bad request"}}'
      stub_request(:post, url).to_return(status: 400, body: body)
      error = expect { client.post("v1/messages", {}) }.must_raise Riffer::APIError

      expect(error.message).must_equal "Example API error (400): bad request"
      expect(error.status).must_equal 400
      expect(error.body).must_equal body
    end

    it "uses a top-level message" do
      stub_request(:post, url).to_return(status: 404, body: '{"message":"not found"}')
      error = expect { client.post("v1/messages", {}) }.must_raise Riffer::APIError

      expect(error.message).must_equal "Example API error (404): not found"
    end

    it "uses a top-level detail" do
      stub_request(:post, url).to_return(status: 401, body: '{"detail":"Missing credentials"}')
      error = expect { client.post("v1/messages", {}) }.must_raise Riffer::APIError

      expect(error.message).must_equal "Example API error (401): Missing credentials"
    end

    it "uses the raw body when the detail is not a string" do
      body = '{"detail":[{"loc":["body","model"],"msg":"Field required"}]}'
      stub_request(:post, url).to_return(status: 422, body: body)
      error = expect { client.post("v1/messages", {}) }.must_raise Riffer::APIError

      expect(error.message).must_equal "Example API error (422): #{body}"
    end

    it "uses an error given as a string" do
      stub_request(:post, url).to_return(status: 404, body: '{"error":"Not Found"}')
      error = expect { client.post("v1/messages", {}) }.must_raise Riffer::APIError

      expect(error.message).must_equal "Example API error (404): Not Found"
    end

    it "unwraps an error wrapped in a one-element array" do
      stub_request(:post, url).to_return(status: 429, body: '[{"error":{"message":"quota exceeded"}}]')
      error = expect { client.post("v1/messages", {}) }.must_raise Riffer::APIError

      expect(error.message).must_equal "Example API error (429): quota exceeded"
    end

    it "uses the raw body when the error is not JSON" do
      stub_request(:post, url).to_return(status: 502, body: "Bad Gateway")
      error = expect { client.post("v1/messages", {}) }.must_raise Riffer::APIError

      expect(error.message).must_equal "Example API error (502): Bad Gateway"
    end

    it "uses the raw body when the error JSON is not an object" do
      stub_request(:post, url).to_return(status: 500, body: '"overloaded"')
      error = expect { client.post("v1/messages", {}) }.must_raise Riffer::APIError

      expect(error.message).must_equal 'Example API error (500): "overloaded"'
    end

    it "takes the message from an overridden error_message" do
      custom = Class.new(client_class) do
        private

        def error_message(parsed, _raw) = "#{parsed.dig(:error, :type)}: #{parsed.dig(:error, :message)}"
      end
      stub_request(:post, url).to_return(status: 400, body: '{"error":{"type":"invalid","message":"no"}}')
      error = expect { custom.new.post("v1/messages", {}) }.must_raise Riffer::APIError

      expect(error.message).must_equal "Example API error (400): invalid: no"
    end
  end

  describe "request body streaming" do
    let(:attempts) { [] }
    let(:params) { { model: "m", data: "A" * 100_000, note: "h\u00e9" } }
    let(:connection) { Faraday.new { |f| f.adapter copy_adapter, attempts } }

    before { Riffer.config.stream_request_bodies = true }
    after { Riffer.config.stream_request_bodies = false }

    it "sends a reader with the same bytes and their length" do
      client_class.new(connection: connection).post("v1/messages", params)

      expect(attempts.map { |a| [a[:reader], a[:body], a[:headers]["content-length"]] }).
        must_equal [[true, params.to_json.b, params.to_json.bytesize.to_s]]
    end

    it "streams through the default connection" do
      stub_request(:post, url).to_return(status: 200, body: "{}")
      client.post("v1/messages", params)

      assert_requested(:post, url, headers: { "Content-Length" => params.to_json.bytesize.to_s }, body: params.to_json)
    end

    it "streams a streaming request" do
      client_class.new(connection: connection).post_stream("v1/messages", params) { |_chunk| nil }

      expect(attempts.first[:reader]).must_equal true
    end

    it "sends a String when the setting is off" do
      Riffer.config.stream_request_bodies = false
      client_class.new(connection: connection).post("v1/messages", params)

      expect(attempts.map { |a| [a[:reader], a[:body]] }).must_equal [[false, params.to_json.b]]
    end

    it "reads the setting on each request" do
      Riffer.config.stream_request_bodies = false
      client = client_class.new(connection: connection)
      Riffer.config.stream_request_bodies = true
      client.post("v1/messages", params)

      expect(attempts.first[:reader]).must_equal true
    end

    it "sends a small body as a String" do
      client_class.new(connection: connection).post("v1/messages", { model: "m" })

      expect(attempts.first[:reader]).must_equal false
    end

    it "adds the fresh reader middleware once to a shared connection" do
      2.times { client_class.new(connection: connection) }

      expect(connection.builder.handlers.count(Riffer::HTTP::JSONBody::FreshReader)).must_equal 1
    end

    it "sends a String when middleware was added after the client was built" do
      client = client_class.new(connection: connection)
      connection.use repeat_middleware
      client.post("v1/messages", params)

      expect(attempts.map { |a| a[:reader] }).must_equal [false, false]
    end

    it "sends a String on a connection already used" do
      connection.post(url, "{}")
      client_class.new(connection: connection).post("v1/messages", params)

      expect(attempts.last[:reader]).must_equal false
    end

    it "sends a String through Faraday's JSON request middleware" do
      connection = Faraday.new do |f|
        f.request :json
        f.adapter copy_adapter, attempts
      end
      client_class.new(connection: connection).post("v1/messages", params)

      expect(attempts.map { |a| [a[:reader], a[:body]] }).must_equal [[false, params.to_json.b]]
    end

    it "resends the whole body on a retry after a full read" do
      connection = Faraday.new do |f|
        f.use repeat_middleware
        f.adapter copy_adapter, attempts
      end
      client_class.new(connection: connection).post("v1/messages", params)

      expect(attempts.map { |a| a[:body] }).must_equal [params.to_json.b] * 2
    end

    it "resends the whole body on a retry after an upload cut halfway" do
      connection = Faraday.new do |f|
        f.use retry_dropped_middleware
        f.adapter copy_adapter, attempts, cut: 50_000
      end
      client_class.new(connection: connection).post("v1/messages", params)

      expect(attempts.map { |a| a[:body].bytesize }).must_equal [50_000, params.to_json.bytesize]
      expect(attempts.last[:body]).must_equal params.to_json.b
    end
  end

  describe "#post_stream" do
    def collect(client)
      chunks = []
      client.post_stream("v1/messages", {}) { |chunk| chunks << chunk }
      chunks
    end

    it "yields the streamed body" do
      stub_request(:post, url).to_return(status: 200, body: "data: one\n\ndata: two\n\n")

      expect(collect(client).join).must_equal "data: one\n\ndata: two\n\n"
    end

    it "asks for an uncompressed event stream" do
      stub = stub_request(:post, url).
        with(headers: { "Accept" => "text/event-stream", "Accept-Encoding" => "identity", "x-api-key" => "secret" }).
        to_return(status: 200, body: "")
      collect(client)

      assert_requested stub
    end

    it "raises Riffer::APIError with the streamed error body and yields nothing" do
      body = '{"error":{"message":"overloaded"}}'
      stub_request(:post, url).to_return(status: 529, body: body)
      chunks = []
      error = expect { client.post_stream("v1/messages", {}) { |chunk| chunks << chunk } }.must_raise Riffer::APIError

      expect(error.message).must_equal "Example API error (529): overloaded"
      expect(error.body).must_equal body
      expect(chunks).must_be_empty
    end

    it "yields the whole body once when the adapter does not stream" do
      connection = Faraday.new do |f|
        f.adapter :test do |stubs|
          stubs.post(url) { [200, {}, "data: one\n\n"] }
        end
      end

      expect(collect(client_class.new(connection: connection))).must_equal ["data: one\n\n"]
    end

    it "raises Riffer::APIError when a non-streaming adapter gets a failing status" do
      connection = Faraday.new do |f|
        f.adapter :test do |stubs|
          stubs.post(url) { [401, {}, '{"error":{"message":"invalid key"}}'] }
        end
      end
      error = expect { collect(client_class.new(connection: connection)) }.must_raise Riffer::APIError

      expect(error.message).must_equal "Example API error (401): invalid key"
    end

    it "yields every chunk after the response when the adapter passes no env" do
      connection = Faraday.new(headers: { "x-status" => "200" }) { |f| f.adapter two_arg_adapter }

      expect(collect(client_class.new(connection: connection)).join).must_equal "data: a\n\ndata: b\n\n"
    end

    it "raises Riffer::APIError with every chunk when the adapter passes no env" do
      connection = Faraday.new(headers: { "x-status" => "500" }) { |f| f.adapter two_arg_adapter }
      error = expect { collect(client_class.new(connection: connection)) }.must_raise Riffer::APIError

      expect(error.body).must_equal "data: a\n\ndata: b\n\n"
    end

    it "raises Riffer::Error when the stream restarts after data was yielded" do
      stub_request(:post, url).to_return(status: 200, body: "data: one\n\n")
      connection = Faraday.new { |f| f.use repeat_middleware }
      error = expect { collect(client_class.new(connection: connection)) }.must_raise Riffer::Error

      expect(error.message).must_match(/stream restarted after data was delivered/)
    end

    it "streams a retry that starts before any data was yielded" do
      stub_request(:post, url).to_return(
        { status: 429, body: '{"error":{"message":"slow down"}}' },
        { status: 200, body: "data: ok\n\n" },
      )
      retry_on_rate_limit = Class.new(repeat_middleware) do
        def repeat?(response) = response.status == 429
      end
      connection = Faraday.new { |f| f.use retry_on_rate_limit }

      expect(collect(client_class.new(connection: connection))).must_equal ["data: ok\n\n"]
    end
  end

  describe "response headers" do
    let(:metadata_class) do
      Class.new(client_class) do
        private

        def provider_metadata(headers) = { "upstream" => headers["X-UPSTREAM"] }.compact
      end
    end
    let(:client) { metadata_class.new }

    def metadata(response) = response[:riffer_provider_metadata]

    def post(client) = client.post("v1/messages", {})

    def post_stream(client)
      [].tap { |yielded| client.post_stream("v1/messages", {}) { |*values| yielded << values } }
    end

    def retrying_client
      stub_request(:post, url).to_return(
        { status: 529, headers: { "x-upstream" => "first" }, body: "{}" },
        { status: 200, headers: { "x-upstream" => "second" }, body: "{}" },
      )
      retry_overloaded = Class.new(repeat_middleware) do
        def repeat?(response) = response.status == 529
      end
      metadata_class.new(connection: Faraday.new { |f| f.use retry_overloaded })
    end

    def env_less_client(status)
      adapter = Class.new(two_arg_adapter) do
        def save_response(env, status, body) = super(env, status, body, { "X-Upstream" => "noenv" })
      end
      metadata_class.new(connection: Faraday.new(headers: { "x-status" => status }) { |f| f.adapter adapter })
    end

    it "add the hook's metadata to the response of post" do
      stub_request(:post, url).to_return(status: 200, headers: { "x-upstream" => "a" }, body: '{"id":"1"}')

      expect(post(client)).must_equal({ id: "1", riffer_provider_metadata: { "upstream" => "a" } })
    end

    it "leave the response of post alone when the hook returns nothing" do
      stub_request(:post, url).to_return(status: 200, body: '{"id":"1"}')

      expect(post(client)).must_equal({ id: "1" })
    end

    it "are on the error when post gets a failing status" do
      stub_request(:post, url).to_return(status: 429, headers: { "x-upstream" => "a" }, body: "{}")
      error = expect { post(client) }.must_raise Riffer::APIError

      expect(error.headers["X-UPSTREAM"]).must_equal "a"
    end

    it "yield the hook's metadata with the first chunk only" do
      adapter = Class.new(Faraday::Adapter) do
        def call(env)
          super
          env.stream_response do |&on_data|
            env.status = 200
            env.response_headers = Faraday::Utils::Headers.new("x-upstream" => "a")
            %w[one two].each { |chunk| on_data.call(chunk) }
          end
          save_response(env, 200, "", { "X-Upstream" => "a" })
          @app.call(env)
        end
      end
      yielded = post_stream(metadata_class.new(connection: Faraday.new { |f| f.adapter adapter }))

      expect(yielded).must_equal [["one", { "upstream" => "a" }], ["two", nil]]
    end

    it "are on the error when post_stream gets a failing status" do
      stub_request(:post, url).to_return(status: 500, headers: { "x-upstream" => "a" }, body: "{}")
      error = expect { post_stream(client) }.must_raise Riffer::APIError

      expect(error.headers["x-Upstream"]).must_equal "a"
    end

    it "yield the hook's metadata with the held body when the adapter passes no env" do
      expect(post_stream(env_less_client("200")).map(&:last)).must_equal [{ "upstream" => "noenv" }]
    end

    it "are on the error when the adapter passes no env" do
      error = expect { post_stream(env_less_client("500")) }.must_raise Riffer::APIError

      expect(error.headers["X-UPSTREAM"]).must_equal "noenv"
    end

    it "come from the final attempt of a retried post" do
      expect(metadata(post(retrying_client))).must_equal({ "upstream" => "second" })
    end

    it "come from the final attempt of a retried post_stream" do
      expect(post_stream(retrying_client)).must_equal [["{}", { "upstream" => "second" }]]
    end

    it "keeps header values out of the error's message and inspect" do
      stub_request(:post, url).to_return(status: 500, headers: { "x-upstream" => "s3cret" }, body: "{}")
      error = expect { post(client) }.must_raise Riffer::APIError

      expect([error.message, error.inspect, error.full_message].join).wont_include "s3cret"
    end
  end
end
