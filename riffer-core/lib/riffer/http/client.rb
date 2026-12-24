# frozen_string_literal: true
# rbs_inline: enabled

require "faraday"
require "json"

class Riffer::HTTP::Client
  # @rbs @connection: Faraday::Connection
  # @rbs @extra_headers: Hash[String, String]

  DEFAULT_OPEN_TIMEOUT = 10 #: Integer
  DEFAULT_READ_TIMEOUT = 600 #: Integer

  # Sits among the API's own fields in a response, so the name has to be one no API uses.
  PROVIDER_METADATA_KEY = :riffer_provider_metadata #: Symbol

  # +headers+ are sent on every request and win over the subclass's auth and
  # version headers, as do headers set on the +connection+.
  #
  # @rbs headers: Hash[String, String]
  # @rbs connection: Faraday::Connection?
  # @rbs return: void
  def initialize(headers: {}, connection: nil)
    @extra_headers = headers
    @connection = connection || Faraday.new(
      request: { open_timeout: DEFAULT_OPEN_TIMEOUT, read_timeout: DEFAULT_READ_TIMEOUT },
    )
    # Faraday rejects new middleware after a connection's first request, so this
    # can't wait until stream_request_bodies is turned on.
    builder = @connection.builder
    builder.use(Riffer::HTTP::JSONBody::FreshReader) unless builder.locked? || fresh_reader_last?
  end

  # Subclasses hold credentials in ivars, which the default inspect would print.
  #
  # @rbs return: String
  def inspect
    "#<#{self.class.name}>"
  end

  # Raises Riffer::APIError on a non-success status.
  #
  # @rbs path: String
  # @rbs body: Hash[Symbol, untyped]
  # @rbs return: Hash[Symbol, untyped]
  def post(path, body)
    response = request(path, body)
    raise_api_error!(response) unless response.success?
    parsed = JSON.parse(response.body, symbolize_names: true)
    metadata = provider_metadata(response.headers)
    metadata.empty? ? parsed : parsed.merge(PROVIDER_METADATA_KEY => metadata)
  end

  # Yields the provider metadata with the first chunk, and nil with the rest.
  # Raises Riffer::APIError on a non-success status; the error body is never yielded.
  #
  # @rbs path: String
  # @rbs body: Hash[Symbol, untyped]
  # @rbs &: (String, Hash[String, String]?) -> void
  # @rbs return: void
  def post_stream(path, body, &)
    streamed = false
    yielded = false
    held = +""

    # A proc, not a lambda: httpx and typhoeus pass no env. Without one the
    # status is unknown until the response returns, so every chunk is held.
    on_data = proc do |chunk, bytes_received, env|
      streamed = true
      # Faraday restarts bytes_received on each attempt. httpx passes the chunk
      # size instead, so attempts are only told apart when there is an env.
      if env && bytes_received == chunk.bytesize
        if yielded
          raise Riffer::Error, "the stream restarted after data was delivered; " \
                               "retry middleware must not retry streaming requests mid-body"
        end
        held.clear
      end

      if env&.success?
        unless chunk.empty?
          metadata = provider_metadata(env.response_headers) unless yielded
          yielded = true
          yield(chunk, metadata)
        end
      else
        held << chunk
      end
    end

    response = request(path, body, on_data: on_data)
    unyielded = streamed ? held : response.body
    raise_api_error!(response, unyielded) unless response.success?
    yield(unyielded, provider_metadata(response.headers)) unless unyielded.empty?
  end

  private

  # Override to put values from a successful response's headers on the assistant
  # message, where they are saved with the history.
  #
  # @rbs (Hash[String, String] _headers) -> Hash[String, String]
  def provider_metadata(_headers)
    {}
  end

  # @rbs path: String
  # @rbs return: String
  def url_for(path)
    raise NotImplementedError, "Subclasses must implement #url_for"
  end

  # Called per request so short-lived credentials can refresh.
  #
  # @rbs return: Hash[String, String]
  def headers
    raise NotImplementedError, "Subclasses must implement #headers"
  end

  # @rbs return: String
  def error_label
    raise NotImplementedError, "Subclasses must implement #error_label"
  end

  # @rbs parsed: Hash[Symbol, untyped]
  # @rbs raw: String
  # @rbs return: String
  def error_message(parsed, raw)
    error = parsed[:error]
    detail = parsed[:detail]
    case error
    when Hash then error[:message] || parsed[:message] || raw
    when String then error
    else parsed[:message] || (detail.is_a?(String) ? detail : raw)
    end
  end

  # Headers go on the request, never on the connection, which may be shared
  # across fibers and keeps whatever headers the caller configured on it.
  # Faraday matches header names case-insensitively, so a caller's header
  # replaces the subclass's whatever its casing. The content and encoding
  # headers below are always riffer's: the body and the stream depend on them.
  #
  # @rbs path: String
  # @rbs body: Hash[Symbol, untyped]
  # @rbs on_data: Proc?
  # @rbs return: Faraday::Response
  def request(path, body, on_data: nil)
    @connection.post(url_for(path)) do |req|
      req.headers.update(@extra_headers)
      headers.each { |name, value| req.headers[name] ||= value }
      req.headers["content-type"] = "application/json"
      if on_data
        req.headers["accept"] = "text/event-stream"
        # Net::HTTP buffers a gzip body until EOF, which stalls the stream.
        req.headers["accept-encoding"] = "identity"
        req.options.on_data = on_data
      end
      json_body = Riffer::HTTP::JSONBody.build(body) if stream_request_body?
      req.body = json_body || body.to_json
    end
  end

  # @rbs return: bool
  def stream_request_body?
    Riffer.config.stream_request_bodies && fresh_reader_last? &&
      # Faraday's :json middleware encodes any body that isn't a String, so it
      # would encode this one a second time.
      !@connection.builder.handlers.include?(Faraday::Request::Json)
  end

  # @rbs return: bool
  def fresh_reader_last?
    # Retry middleware re-runs only the middleware after it.
    @connection.builder.handlers.last == Riffer::HTTP::JSONBody::FreshReader
  end

  # @rbs response: Faraday::Response
  # @rbs raw: String
  # @rbs return: bot
  def raise_api_error!(response, raw = response.body)
    status = response.status #: Integer
    parsed = begin
      JSON.parse(raw, symbolize_names: true)
    rescue JSON::ParserError
      nil
    end
    # Vertex AI wraps its error object in a one-element array.
    parsed = parsed.first if parsed.is_a?(Array) && parsed.length == 1
    fields = parsed.is_a?(Hash) ? parsed : {} #: Hash[Symbol, untyped]

    message = "#{error_label} API error (#{status}): #{error_message(fields, raw)}"
    raise Riffer::APIError.new(message, status: status, body: raw, headers: response.headers)
  end
end
