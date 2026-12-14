# frozen_string_literal: true
# rbs_inline: enabled

require "json"

# Keeps the openai gem's retries, timeouts and error classes while config.future.openrouter_http_client is off.
class Riffer::Providers::OpenRouter::GemTransport
  # @rbs @client: untyped

  #--
  #: (untyped) -> void
  def initialize(client)
    @client = client
  end

  # The gem builds the URL from its own base_url, so the path is unused.
  #--
  #: (String, Hash[Symbol, untyped]) -> Hash[Symbol, untyped]
  def post(_path, body)
    JSON.parse(wire_json(@client.chat.completions.create(**body)), symbolize_names: true)
  end

  #--
  #: (String, Hash[Symbol, untyped]) { (String) -> void } -> void
  def post_stream(_path, body)
    # The gem adds stream: true itself.
    stream = @client.chat.completions.stream_raw(**body.except(:stream))
    begin
      stream.each { |chunk| yield "data: #{wire_json(chunk)}\n\n" }
    ensure
      # The gem doesn't close the SSE socket when iteration is interrupted (raise / fiber cancellation), so it
      # leaks until GC. close is idempotent and a no-op after EOF.
      stream.close
    end
  end

  private

  # The gem's models keep fields outside the spec in their raw data, and coerce enum values to Symbols, which JSON
  # writes back as the wire's Strings.
  #--
  #: (untyped) -> String
  def wire_json(model)
    JSON.generate(model.to_h)
  end
end
