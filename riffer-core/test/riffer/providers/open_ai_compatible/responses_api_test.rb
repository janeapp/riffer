# frozen_string_literal: true

require "test_helper"

describe Riffer::Providers::OpenAICompatible::ResponsesAPI do
  let(:provider_class) do
    Class.new(Riffer::Providers::OpenAICompatible::ResponsesAPI) do
      private

      def build_client
        Riffer::Providers::OpenAI::Client.new(api_key: "secret", base_url: "https://llm.example.test/v1")
      end

      def reasoning_format = "vendor-v1"
    end
  end
  let(:provider) { provider_class.new }
  let(:messages) { [Riffer::Messages::User.new("Hi")] }

  def request(options)
    provider.send(:build_request_params, provider_request(messages, "vendor-model", options))
  end

  it "generates through the subclass's client" do
    response = {
      id: "resp_1",
      object: "response",
      created_at: 0,
      model: "vendor-model-1",
      status: "completed",
      output: [
        {
          type: "message",
          id: "msg_1",
          role: "assistant",
          status: "completed",
          content: [{ type: "output_text", text: "Hello", annotations: [] }],
        },
      ],
    }
    stub = stub_request(:post, "https://llm.example.test/v1/responses").
      with(body: '{"input":[{"role":"user","content":"Hi"}],"model":"vendor-model"}').
      to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: response.to_json)

    result = provider.generate_text(prompt: "Hi", model: "vendor-model")

    assert_requested stub
    expect([result.content, result.finish_reason, result.model]).must_equal ["Hello", :stop, "vendor-model-1"]
  end

  it "streams through the subclass's client" do
    events = [
      { type: "response.output_text.delta", delta: "Hello" },
      { type: "response.completed", response: { status: "completed", model: "vendor-model-1" } },
    ]
    stub = stub_request(:post, "https://llm.example.test/v1/responses").
      with(body: '{"input":[{"role":"user","content":"Hi"}],"model":"vendor-model","stream":true}').
      to_return(status: 200, body: events.map { |event| "event: #{event[:type]}\ndata: #{event.to_json}\n\n" }.join)

    stream_events = provider.stream_text(prompt: "Hi", model: "vendor-model").to_a

    assert_requested stub
    expect(stream_events.grep(Riffer::StreamEvents::TextDone).map(&:content)).must_equal ["Hello"]
  end

  it "sends tags only as metadata" do
    params = request(tags: { "team" => "growth", "user_id" => "u_1" })

    expect(params.except(:input, :model)).must_equal({ metadata: { "team" => "growth", "user_id" => "u_1" } })
  end

  it "sends the reasoning effort with an automatic summary" do
    expect(request(reasoning: "low")[:reasoning]).must_equal({ effort: "low", summary: "auto" })
  end

  it "rejects web search" do
    error = expect { request(web_search: true) }.must_raise Riffer::ArgumentError
    expect(error.message).must_match "does not support web search"
  end

  it "rejects deferred tools loaded natively" do
    tool = stub_tool("ListEvents") { description "Lists calendar events" }

    error = expect { request(deferred_tools: [tool]) }.must_raise Riffer::ArgumentError
    expect(error.message).must_match "does not load deferred tools natively"
  end

  describe "unsupported options" do
    let(:provider) do
      Class.new(provider_class) do
        private

        def unsupported_options = %i[metadata include truncation]
        def web_search_tool(_web_search) = { type: "vendor_search" }
      end.new
    end

    it "leaves out the fields riffer adds itself" do
      params = request(tags: { "team" => "growth" }, web_search: true)

      expect(params.except(:input, :model)).must_equal({ tools: [{ type: "vendor_search" }] })
    end

    it "raises when the caller asks for one" do
      error = expect { request(truncation: "auto") }.must_raise Riffer::ArgumentError
      expect(error.message).must_match(/does not support truncation\z/)
    end
  end

  it "tags captured reasoning with the subclass's format" do
    item = { type: "reasoning", id: "rs_1", summary: [], encrypted_content: "enc" }

    expect(provider.send(:build_reasoning_parts, item).map(&:format)).must_equal ["vendor-v1"]
  end

  it "streams raw reasoning text" do
    item = { type: "reasoning", id: "rs_1", summary: [], content: [{ type: "reasoning_text", text: "Think" }] }
    events = [
      { type: "response.reasoning_text.delta", item_id: "rs_1", delta: "Thi" },
      { type: "response.reasoning_text.delta", item_id: "rs_1", delta: "nk" },
      { type: "response.output_item.done", item: item },
      { type: "response.completed", response: { status: "completed" } },
    ]
    stub_request(:post, "https://llm.example.test/v1/responses").
      to_return(status: 200, body: events.map { |event| "data: #{event.to_json}\n\n" }.join)

    stream_events = provider.stream_text(prompt: "Hi", model: "vendor-model").to_a

    expect(stream_events.grep(Riffer::StreamEvents::ReasoningDelta).map(&:content)).must_equal %w[Thi nk]
    expect(stream_events.grep(Riffer::StreamEvents::ReasoningDone).filter_map { |event| event.part.text }).
      must_equal ["Think"]
  end

  it "requires a subclass to name its reasoning format" do
    bare = Class.new(Riffer::Providers::OpenAICompatible::ResponsesAPI).new

    expect { bare.send(:reasoning_format) }.must_raise NotImplementedError
  end

  describe "file data with stream_request_bodies" do
    after { Riffer.config.stream_request_bodies = false }

    {
      "image/png" => ->(result) { result[:image_url] },
      "application/pdf" => ->(result) { result[:file_data] },
    }.each do |media_type, extract|
      it "joins the #{media_type} data URI when off" do
        file = Riffer::Messages::User::FilePart.new(data: "QUJD", media_type: media_type)
        result = extract.call(provider.send(:convert_file_part_to_openai_format, file))

        expect(result).must_be_instance_of String
        expect(result).must_equal "data:#{media_type};base64,QUJD"
      end

      it "defers joining the #{media_type} data URI when on" do
        Riffer.config.stream_request_bodies = true
        file = Riffer::Messages::User::FilePart.new(data: "QUJD", media_type: media_type)
        result = extract.call(provider.send(:convert_file_part_to_openai_format, file))

        expect(result).must_be_instance_of Riffer::HTTP::DataURI
        expect(result.to_json).must_equal "data:#{media_type};base64,QUJD".to_json
      end
    end
  end
end
