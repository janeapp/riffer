# frozen_string_literal: true

require "test_helper"

describe Riffer::Providers::OpenAI::GemTransport do
  # Stands in for an openai gem model: a type the gem coerces to a Symbol, and its data as to_h.
  def event(type, payload = {})
    model = Object.new
    model.define_singleton_method(:type) { type }
    model.define_singleton_method(:to_h) { { type: type, **payload } }
    model
  end

  def gem_client(response: nil, events: [], on_stream: nil)
    stream = Object.new
    stream.define_singleton_method(:each) { |&block| events.each(&block) }
    stream.define_singleton_method(:close) { @closed = true }
    stream.define_singleton_method(:closed?) { @closed == true }
    responses = Object.new
    responses.define_singleton_method(:create) { |_body| response }
    responses.define_singleton_method(:stream) do |body|
      on_stream&.call(body)
      stream
    end
    client = Object.new
    client.define_singleton_method(:responses) { responses }
    [client, stream]
  end

  def chunks(transport, body = { model: "m", stream: true })
    collected = []
    transport.post_stream("responses", body) { |chunk| collected << chunk }
    collected
  end

  it "returns the response as wire JSON, with enum values as Strings" do
    client, = gem_client(response: event(:response, { status: :completed }))

    expect(Riffer::Providers::OpenAI::GemTransport.new(client).post("responses", {})).must_equal(
      { type: "response", status: "completed" },
    )
  end

  it "streams each event as an SSE frame and lets the gem add stream: true" do
    sent = nil
    client, = gem_client(events: [event(:"response.completed")], on_stream: ->(body) { sent = body })

    expect(chunks(Riffer::Providers::OpenAI::GemTransport.new(client))).must_equal(
      ["data: {\"type\":\"response.completed\"}\n\n"],
    )
    expect(sent).must_equal({ model: "m" })
  end

  it "passes on an event type the gem doesn't know as its wire JSON" do
    unknown = OpenAI::Helpers::Streaming::UnknownStreamEvent.new(data: { type: "response.some_future_event", n: 1 })
    client, = gem_client(events: [unknown])

    expect(chunks(Riffer::Providers::OpenAI::GemTransport.new(client))).must_equal(
      ["data: {\"type\":\"response.some_future_event\",\"n\":1}\n\n"],
    )
  end

  it "skips in-stream error events" do
    client, = gem_client(events: [event(:error, { code: "server_error" }), event(:"response.completed")])

    expect(chunks(Riffer::Providers::OpenAI::GemTransport.new(client)).size).must_equal 1
  end

  it "closes the stream when the consumer stops early" do
    client, stream = gem_client(events: [event(:"response.completed")])

    expect { Riffer::Providers::OpenAI::GemTransport.new(client).post_stream("responses", {}) { raise "stop" } }.
      must_raise RuntimeError
    expect(stream.closed?).must_equal true
  end
end
