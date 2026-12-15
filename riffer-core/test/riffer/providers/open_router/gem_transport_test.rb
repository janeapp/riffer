# frozen_string_literal: true

require "test_helper"

describe Riffer::Providers::OpenRouter::GemTransport do
  # Stands in for an openai gem model, whose to_h is its raw data.
  def model(data)
    stub = Object.new
    stub.define_singleton_method(:to_h) { data }
    stub
  end

  def gem_client(response: nil, chunks: [], on_stream: nil)
    stream = Object.new
    stream.define_singleton_method(:each) { |&block| chunks.each(&block) }
    stream.define_singleton_method(:close) { @closed = true }
    stream.define_singleton_method(:closed?) { @closed == true }
    completions = Object.new
    completions.define_singleton_method(:create) { |**_body| response }
    completions.define_singleton_method(:stream_raw) do |**body|
      on_stream&.call(body)
      stream
    end
    chat = Object.new
    chat.define_singleton_method(:completions) { completions }
    client = Object.new
    client.define_singleton_method(:chat) { chat }
    [client, stream]
  end

  it "returns the completion as wire JSON, keeping fields outside the spec and enum values as Strings" do
    client, = gem_client(response: model({ choices: [{ finish_reason: :stop, native_finish_reason: "end_turn" }] }))

    expect(Riffer::Providers::OpenRouter::GemTransport.new(client).post("chat/completions", {})).must_equal(
      { choices: [{ finish_reason: "stop", native_finish_reason: "end_turn" }] },
    )
  end

  it "streams each chunk as an SSE frame and lets the gem add stream: true" do
    sent = nil
    client, = gem_client(chunks: [model({ model: "m" })], on_stream: ->(body) { sent = body })
    collected = []

    transport = Riffer::Providers::OpenRouter::GemTransport.new(client)
    transport.post_stream("chat/completions", { model: "m", stream: true }) { |chunk| collected << chunk }

    expect(collected).must_equal ["data: {\"model\":\"m\"}\n\n"]
    expect(sent).must_equal({ model: "m" })
  end

  it "closes the stream when the consumer stops early" do
    client, stream = gem_client(chunks: [model({})])

    transport = Riffer::Providers::OpenRouter::GemTransport.new(client)

    expect { transport.post_stream("chat/completions", {}) { raise "stop" } }.must_raise RuntimeError
    expect(stream.closed?).must_equal true
  end

  it "closes the stream once it ends" do
    client, stream = gem_client

    Riffer::Providers::OpenRouter::GemTransport.new(client).post_stream("chat/completions", {}) { nil }

    expect(stream.closed?).must_equal true
  end
end
