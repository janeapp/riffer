# frozen_string_literal: true
# rbs_inline: enabled

require "json"

# Keeps the openai gem's retries, timeouts and error classes while config.future.openai_http_client is off.
class Riffer::Providers::OpenAI::GemTransport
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
    wire(@client.responses.create(body))
  end

  #--
  #: (String, Hash[Symbol, untyped]) { (String) -> void } -> void
  def post_stream(_path, body)
    # The gem adds stream: true itself.
    stream = @client.responses.stream(body.except(:stream))
    begin
      stream.each do |event|
        # Raising Riffer::APIError on an in-stream error event comes with config.future.openai_http_client;
        # here the stream ends without a terminal event instead.
        next if event.type == :error

        yield "data: #{wire_json(event)}\n\n"
      end
    ensure
      # The gem doesn't close the SSE socket when iteration is interrupted (raise / fiber cancellation), so it
      # leaks until GC. close is idempotent and a no-op after EOF.
      stream.close
    end
  end

  private

  #--
  #: (untyped) -> Hash[Symbol, untyped]
  def wire(model)
    JSON.parse(wire_json(model), symbolize_names: true)
  end

  # The gem coerces enum values to Symbols, which JSON writes back as the wire's Strings. Serialized from to_h
  # because an event type the gem doesn't know arrives as an UnknownStreamEvent, which has no to_json of its own.
  #--
  #: (untyped) -> String
  def wire_json(model)
    JSON.generate(model.to_h)
  end
end
